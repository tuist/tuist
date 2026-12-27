---
{
  "title": "Amp",
  "titleTemplate": ":title | 整合 | 指南 | Tuist",
  "description": "將 Tuist 自動化事件 (例如測試變得不穩定) 傳送到持續運行的 Amp 執行緒，由其調查並採取行動。"
}
---
# Amp {#amp}

[Amp](https://ampcode.com) 執行緒可以接收 webhook。將 Tuist 自動化指向其中一個執行緒，每當自動化觸發時 (例如測試變得不穩定)，持續運行的執行緒就會喚醒，並掌握測試、專案和儀表板連結。你可以告訴執行緒如何處理每個事件：查看測試的歷史記錄、在新執行緒中開啟修復，或發布到你的團隊的 [Space](https://ampcode.com/docs/spaces) 或 Slack，或只是維護一個持續更新的清單。

它使用與任何其他接收器相同的已簽名 <.localized_link href="/guides/integrations/webhooks">webhook</.localized_link>，加上一個小型 Amp 外掛程式來檢查簽名並將每個事件轉換為執行緒中的訊息。

## 設定 {#setup}

你需要一個 Amp 工作區，具備 [orbs](https://ampcode.com/docs/orbs) 以及在 Tuist 帳號中管理 webhook 與<.localized_link href="/guides/features/automations">自動化</.localized_link>的權限。

1. **安裝外掛程式。** 它只有一個檔案， [`tuist-webhooks.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-webhooks.ts). 在執行緒中向 Amp 提出請求：

   > 將 <https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-webhooks.ts> 新增到我們的 workspace 外掛程式中。

   改為要求「my personal plugins」以僅為自己安裝，或將檔案儲存為儲存庫中的 `.amp/plugins/tuist-webhooks.ts` 以僅在該處使用。在執行緒要求它監聽之前，此外掛程式不會執行任何操作。

2. **將 Tuist MCP 伺服器連線至執行緒。** 新增 [Tuist MCP 伺服器](/guides/features/agentic-coding/mcp) 至 Amp，並以管理你的 Tuist 帳號與專案的身分登入。執行緒會使用它來為你設定 Tuist，並在後續調查每項測試。

3. **要求執行緒開始監聽。** 啟動一個 Orb 執行緒（若你有使用 Space，請在 Space 中啟動），並告訴它要監控哪個帳號與專案，以及針對每個事件採取什麼動作，例如：

   > 監聽 acme/app 中的不穩定測試。對於每個變得不穩定的測試，使用 Tuist MCP 伺服器檢視其近期的測試執行，如果原因在於我們的程式碼，請啟動一個執行緒來修復它。無論結果如何，都在 Space 中發布一行摘要。

   執行緒會使用你的帳號呼叫外掛程式的 `tuist_webhooks_listen` 工具。外掛程式會為該執行緒註冊一個 webhook URL、產生簽名密鑰，並透過 Tuist MCP 伺服器使用這兩者建立一個 Tuist webhook 端點，訂閱 **automation.triggered** 和 **automation.recovered**. URL 和密鑰都不會顯示在執行緒中。接著，執行緒會建立一個包含 **傳送 webhook** 動作來處理該端點 (`create_automation_alert`)，或在與你確認後將該動作新增至現有的自動化流程中。在新增會靜默或跳過測試的動作前，它會先詢問你。

若要改為手動設定 Tuist，請要求執行緒在不指定帳號的情況下開始監聽。它會在訊息框上方顯示一個 **複製 Tuist webhook URL** 按鈕；請將該 URL 視為密碼。在你的帳號中，開啟 **Webhooks**, 點選 **新增端點**, 貼上 URL，並訂閱 **automation.triggered** 和 **automation.recovered**. 將 Tuist 僅顯示一次的簽名密鑰儲存為名為 `TUIST_WEBHOOK_SECRET` 的 Amp 密鑰，存放在專案或你個人的設定中，絕對不要放在執行緒裡。接著，在專案中開啟 [設定](https://ampcode.com/docs/orbs/handling-secrets) 切勿在討論串中。接著，在 Tuist 帳號中開啟 **自動化**, 檢查...下的專案 **位置**, 點選 **新增動作 → 傳送 Webhook** 在自動化上，並選擇端點；將其新增至 **復原** 也能在測試恢復時收到通知。外掛會捨棄所有簽章未通過驗證的請求。

從那時起，每當自動化針對測試觸發或復原時，討論串就會收到如下訊息：

```text
Tuist automation "Flaky test detection" triggered for AppTests/LoginTests/testRetry in acme/app.
```

接著是 JSON 格式的事件詳細資訊：其類型與 `id`、自動化、測試案例 ID，以及測試案例的儀表板 `url`.

若要改為對帳戶中被標記為不穩定的每個測試做出反應，無論是由誰標記的，請將端點訂閱至 **test_case.updated**. 外掛程式只會轉寄將測試標記為不穩定的更新。請訂閱其中之一：若兩者皆訂閱，由包含「傳送 Webhook」動作的自動化所標記的測試將會收到兩次。

## 注意事項 {#good-to-know}

- **保留討論串。** 封存監聽討論串會暫停傳送，並使其 URL 停止接受事件，直到你恢復為止。工作區中的討論串無法延後，因此討論串會在該處保持可見。
- **每個討論串都有自己的 URL。** 要求另一個討論串監聽會為其提供新的 URL；請更新 Tuist 端點以將事件移至該處。在 Amp 的觸發器設定中刪除舊討論串的 Webhook。
- **流量** Amp Webhook 接受突發的 10 個事件，然後每分鐘 10 個。當它忙碌時，會以 `Retry-After` 回應 `429`，而 Tuist 會等待該段時間後再重試，且不會耗用傳送的重新嘗試次數。啟用「 **套用至現有相符項目** 」於繁忙的專案上可能會一次排入許多事件；它們會在接下來的幾分鐘內送達。
- **至少傳送一次** Tuist 在重試時會重複使用事件 `id`，而外掛程式會跳過已處理的 ID。
- **事件詳細資訊** 討論串會收到識別碼與連結，而非測試紀錄。請將 <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP 伺服器</.localized_link> 連線至討論串，以便其讀取執行、失敗與歷史紀錄。
