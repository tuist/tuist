---
{
  "title": "Amp",
  "titleTemplate": ":title | 整合 | 指南 | Tuist",
  "description": "將 Tuist 自動化事件（例如測試變得不穩定）傳送到持續運行嘅 Amp thread，由佢調查並採取相應行動。"
}
---
# Amp {#amp}

[Amp](https://ampcode.com) Thread 可以接收 webhook。將 Tuist 自動化指向其中一個 thread，每次自動化觸發時（例如測試變得不穩定），持續運行嘅 thread 就會被喚醒，並掌握測試、專案同儀表板嘅連結。你可以指示 thread 如何處理每個事件：調查測試歷史、喺新 thread 開啟修復，或者發佈到你團隊嘅 [Space](https://ampcode.com/docs/spaces) 、Slack，或者只係維護一個持續更新嘅清單。

佢使用同其他接收器一樣經過簽名驗證嘅 <.localized_link href="/guides/integrations/webhooks">webhook</.localized_link>，加上一個小型 Amp 插件嚟檢查簽名，並將每個事件轉換為 thread 中嘅訊息。

## 設定步驟 {#setup}

你需要一個配備 [orbs](https://ampcode.com/docs/orbs) 以及喺你嘅 Tuist 帳戶管理 webhook 同 <.localized_link href="/guides/features/automations">Automations</.localized_link> 嘅權限。

1. **安裝插件。** 佢只係一個檔案， [`tuist-webhooks.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-webhooks.ts)。喺 thread 入面問 Amp：

   > 將 <https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-webhooks.ts> 加入我哋嘅 workspace plugins。

   或者改為要求「my personal plugins」嚟只為你安裝，又或者將檔案儲存為儲存庫中嘅 `.amp/plugins/tuist-webhooks.ts` 以便只喺該處使用。喺 thread 要求佢監聽之前，呢個插件唔會執行任何操作。

2. **將 Tuist MCP server 連接至對話串。** 新增 [Tuist MCP server](/guides/features/agentic-coding/mcp) 至 Amp，並以管理你嘅 Tuist 帳戶同專案嘅身份登入。對話串會利用佢幫你設定 Tuist，之後再調查每個測試。

3. **要求對話串進行監聽。** 啟動一個 orb 對話串，如果你有用 Space 嘅話就喺你嘅 Space 入面啟動，然後告訴佢要監控邊個帳戶同專案，以及對每個事件採取咩行動，例如：

   > 監聽 acme/app 嘅不穩定測試。每當有測試變得不穩定，就用 Tuist MCP server 查看佢最近嘅測試執行，如果問題出喺我哋嘅程式碼，就開個對話串去修復。無論結果如何，都喺 Space 發佈一行摘要。

   對話串會使用你嘅帳戶調用插件嘅 `tuist_webhooks_listen` 工具。插件會為該對話串註冊一個 webhook URL，產生簽署密鑰，並透過 Tuist MCP server 用兩者建立一個 Tuist webhook 端點，訂閱 **automation.triggered** 同 **automation.recovered**. URL 同密鑰都唔會顯示喺對話串入面。對話串其後會建立一個自動化，帶有 **傳送 webhook** 動作嚟處理該端點 (`create_automation_alert`)，或者喺同你確認後將動作加入現有嘅自動化。喺加入會靜音或跳過測試嘅動作前，佢會先徵求你嘅同意。

如果想改為手動設定 Tuist，可以要求對話串監聽但唔好指定帳戶。佢會顯示一個 **複製 Tuist webhook URL** 按鈕喺訊息框上方；請將 URL 視為密碼。喺你嘅帳戶入面，開啟 **Webhooks**, ，點擊 **新增端點**, ，貼上 URL，並訂閱 **automation.triggered** 同 **automation.recovered**. 將 Tuist 顯示一次嘅簽署密鑰儲存為名為 `TUIST_WEBHOOK_SECRET` 嘅 Amp 密鑰，放喺專案或你個人嘅 [設定](https://ampcode.com/docs/orbs/handling-secrets) 永遠唔好喺 thread 入面。然後，喺 Tuist 帳戶入面，開啟 **Automations**, 檢查... 下嘅專案 **喺邊度**, ，點擊 **新增動作 → 傳送 webhook** 喺自動化上，然後選擇端點；將佢加入 **復原** 之下，以便喺測試恢復時收到通知。插件會丟棄所有簽名驗證失敗嘅請求。

由那一刻起，每當自動化為測試觸發或復原時，討論串就會收到如下訊息：

```text
Tuist automation "Flaky test detection" triggered for AppTests/LoginTests/testRetry in acme/app.
```

隨後是 JSON 格式的事件詳情：其類型和 `id`、自動化、測試案例 ID，以及測試案例的儀表板 `url`.

若要改為對帳戶中所有被標記為不穩定的測試作出反應，無論是由什麼標記的，請將端點訂閱至 **test_case.updated**. 外掛程式只會轉發將測試標記為不穩定的更新。請訂閱其中之一：若兩者皆訂閱，被帶有「傳送 webhook」動作的自動化標記的測試會收到兩次。

## 須知 {#good-to-know}

- **保留討論串。** 封存監聽討論串會暫停傳送，並使其 URL 停止接收事件，直到你復原為止。Space 中的討論串無法延後，因此討論串會繼續在該處顯示。
- **每個討論串都有自己的 URL。** 讓另一個討論串監聽會為其產生新的 URL；請更新 Tuist 端點以將事件移至該處。在 Amp 的觸發器設定中刪除舊討論串的 webhook。
- **流量** Amp webhook 可接受突發的 10 個事件，之後每分鐘 10 個。當它繁忙時，會以 `429` 和 `Retry-After` 回應，而 Tuist 會等待該段時間後再重試，且不會消耗傳送的重新嘗試次數。啟用 **套用至現有相符項目** 在繁忙的專案上可能會一次排入許多事件；它們會在接下來的幾分鐘內送達。
- **至少送達一次。** Tuist 在重試時會重複使用事件 `id`，而外掛程式會跳過已處理的 ID。
- **事件詳情** 討論串會收到識別碼和連結，而非測試日誌。請將 <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP server</.localized_link> 連接至討論串，以便其讀取執行、失敗和歷史記錄。
