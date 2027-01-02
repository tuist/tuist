---
{
  "title": "Webhooks",
  "titleTemplate": ":title | 整合 | 指南 | Tuist",
  "description": "為 HTTPS 端點訂閱 Tuist 事件，透過簽名負載驗證傳送，並從儀表板檢視每次傳送嘗試。"
}
---
# Webhooks {#webhooks}

Webhooks 讓你的系統能在 Tuist 內發生變更時立即做出反應。每當相關事件發生時 - 例如觀察到新的測試案例、預覽完成上傳、不穩定測試被修復 - Tuist 會向你訂閱了該事件類型的每個端點發送 HTTP POST 請求。請求主體是一個 JSON 信封，每次傳送都帶有一個簽名標頭，你可以使用端點的簽名密鑰來驗證它。

你只需註冊目標 URL、選擇想要的事件，Tuist 就會處理簽名、重試以及傳送稽核日誌。

## 接收 Webhooks 的步驟 {#steps}

你可以透過以下步驟在應用程式中開始接收事件通知：

1. [識別](#event-types) 你的應用程式想要接收的事件。
2. [建立 Webhook 端點](#create-an-endpoint) 作為本機伺服器上的 HTTP 端點 (URL)。
3. 透過 [剖析負載](#payload) 並回傳 [2xx 狀態碼](#responding) ，讓 Tuist 將此次傳送標記為成功。
4. [驗證簽章](#verify-signature) 每個請求上的簽名，以證明其來自 Tuist。
5. 使用 [事件日誌](#inspect-deliveries) 在 Tuist 儀表板中，於建置時進行偵錯。

## 事件類型 {#event-types}

Tuist 根據事件所描述的資源進行分組。信封中的 `type` 欄位使用點分隔表示法（`{resource}.{action}`）- 與你在儀表板中訂閱的值相同。

{{webhook_events_table}}

後續會提供更多事件類型。如果你需要我們尚未發布的類型，請告訴我們，我們會將其新增至目錄中。

## 建立端點 {#create-an-endpoint}

端點依帳號進行設定。開啟 **Webhooks** ，在你的帳號設定中，點擊 **新增端點**, 並提供：

- **名稱** - 端點在列表中顯示的方式。
- **端點 URL** - 必須使用 `https://`.
- **要監聽的事件** - 選擇特定事件，或使用 **全選** 群組層級的全選。Tuist 僅在訂閱的事件之一觸發時，才會向端點發送 POST 請求。

![端點列表，其中包含兩個 Webhook 端點，各自訂閱了兩個事件](/images/guides/integrations/webhooks/endpoints.png)

儲存時，Tuist 會產生新的簽名密鑰並僅顯示一次。請立即將其複製到應用程式的設定中 - 你將無法再次從儀表板取回它。如果遺失了，請使用 **輪換密鑰** 在端點的動作選單中產生新密鑰。

<img src="/images/guides/integrations/webhooks/create-endpoint.png" alt="The Webhook endpoint creation modal with name, URL, and grouped event-type checkboxes" style="max-width: 500px;" />

## 酬載 {#payload}

每次交付皆為單一的 JSON 物件。封套會將特定事件的資源快照包裝於中繼資料中，供你用於去重、路由與稽核交付：

| 欄位     | 說明                                                              |
| --------- | ------------------------------------------------------------------------ |
| `id`      | 此交付的唯一 UUID。重試觸發時可使用它來去重。 |
| `type`    | 點分隔的事件類型，例如 `test_case.updated`.                         |
| `created` | Tuist 將交付加入佇列的 Unix 時間戳記（秒）。           |
| `object`  | 資源快照。結構取決於事件類型。              |

每個事件類型確切的酬載結構描述記錄於 [Tuist API 參考文件](https://tuist.dev/api/docs#section/Webhook-events) 下的 **Webhook 事件** — 每個事件在 `components.schemas` 下皆有對應的 `WebhookXxxEvent` 結構描述，可從程式碼產生器進行 `$ref`。

`test_case.updated` payload 也會攜帶一個 `events` 陣列，列出導致寫入的轉換（`marked_flaky`, `muted`, `unskipped`, …). `actor_user_id` 識別進行手動編輯的使用者，即使其舊版帳戶 ID（`actor_id`）為 null 亦然。較舊的伺服器可能會省略 `actor_user_id`. `alert_id` 識別觸發變更的自動化警示。

測試案例快照包含 `account_handle`, `project_handle`，以及儀表板中測試案例的 `url`。

### 專案事件 {#project-events}

直接訂閱這些事件，即可接收帳號中所有專案的通知，而無需建立自動化。每個 `object` 皆包含 `project_id`.

- `build.failed` 包含 `build_system`, `build_id`（Bazel 的呼叫 ID）、`is_ci` 和 `git_branch`.
- `test_run.failed` 包含 `test_run_id`, `is_ci` 和 `git_branch`.
- `preview.published` 包含 `preview_id`。與 `preview.created`（在 Tuist 建立預覽記錄時觸發）不同，此事件會等待上傳完成。來自遠端建置的私人上傳不會傳送此事件。

透過網路信任且未使用憑證回報的建置與測試失敗不會傳送 Webhook。未知的分支會顯示為空字串。

### 自動化事件 {#automation-events}

若要接收特定規則的事件，請訂閱 `automation.triggered` 或 `automation.recovered`。在<.localized_link href="/guides/features/automations">自動化</.localized_link>中，勾選位於 **條件** 並新增 **傳送 Webhook** 下的 **動作** 或 **復原**, 。僅會顯示帳號中訂閱了相符事件的端點。一次性事件（例如 **預覽已發布** ）沒有復原動作。

`automation` 欄位包含自動化的 `id`, `name` 和 `monitor_type`。`object` 包含測試案例快照、上方列出的專案事件欄位，或受監控指標的 `project_id`, `category`, `current`, `previous`, `deviation` 和條件設定。<.localized_link href="/guides/integrations/amp">Amp</.localized_link> 會使用這些事件在測試變得不穩定時喚醒執行緒。

針對 **支出**, 選擇 `automation.triggered`。此規則涵蓋整個組織，且沒有專案或復原動作。其 `object` 包含 `account_name`, `product`, `measure` (`actual` 或 `projected`), `amount_cents`, `threshold_cents`, `currency` (USD)、`period_start` 與 `period_end`.

### 快照事件 {#snapshot-events}

當專案預設分支上的 commit 相較於前一個包含<.localized_link href="/guides/features/snapshots">快照</.localized_link>的預設分支 commit 變更或移除了快照時，就會發送 `snapshot.changed` 事件，無論該變更是否經過 pull request 審查。僅新增快照不會觸發此事件，且它絕不會導致 CI 失敗。一個事件會涵蓋該 commit 的所有集合、分片與重新執行：當你的 CI 執行 `tuist coverage complete` 時，Tuist 就會發送此事件；若未執行，則會在最後一筆結果產生五分鐘後發送。數小時後重新執行 CI 可能會再次發送此事件，因此請使用 `git_commit_sha` 來識別你已處理過的 commit。

`object` 包含 `account_handle` 與 `project_handle`、用於比較的 `git_commit_sha` 與 `previous_commit_sha`、指向儀表板中該 commit 的 `url`，以及前 100 個變更的 `images`。當 commit 訊息包含 `Amp-Thread-ID` 尾碼，且專案已連線至其 GitHub 儲存庫時，`amp_thread_id` 和 `amp_thread_url` 會指明做出此變更的 Amp thread，以便你的接收器可以將事件轉發至該 thread。

### 請求標頭 {#request-headers}

每個請求還包含以下 HTTP 標頭：

| 標頭              | 說明                                                                                   |
| ------------------- | --------------------------------------------------------------------------------------------- |
| `Content-Type`      | 始終為 `application/json`.                                                                    |
| `User-Agent`        | `Tuist-Webhooks/1.0`.                                                                         |
| `Tuist-Event-Id`    | 與主體中的 `id` 相同的 UUID — 如果你在剖析酬載前記錄標頭，這會很方便。     |
| `Tuist-Event-Type`  | 與主體中的 `type` 相同的字串。                                                            |
| `Tuist-Signature`   | HMAC-SHA256 簽名，格式為 `t={timestamp},v1={hex_digest}` — 請參閱下文。          |
| `Idempotency-Key`   | 與 `id` 相同的 UUID。將請求排入佇列的接收者可使用它來識別重試。             |

## 回應 Webhook {#responding}

若要確認交付，你的端點應傳回任何 `2xx` 狀態碼。`2xx` 範圍之外的任何內容 — 以及連線失敗和逾時 — 都會被視為交付失敗並進行重試。Tuist 不會追蹤 `3xx` 回應，因此請直接在標準 URL 處回應，而不是重新導向。

保持你的處理常式 **快速**: Tuist 最多等待 **10 秒** 的回應。如果你有繁重的工作需要處理（呼叫其他 API、更新資料庫、傳送通知），請接受請求並進行非同步處理。盡早回應也能讓你的系統對下游服務的暫時性延遲更具容錯能力。

## 驗證簽章 {#verify-signature}

任何知道你的端點 URL 的人都可以對其發送 POST 請求。簽章密鑰可讓你的伺服器拒絕任何非來自 Tuist 的請求。

對於每個請求，Tuist 會計算：

```
signed_payload = "{timestamp}.{raw_request_body}"
signature      = HMAC-SHA256(signing_secret, signed_payload)
header         = "t={timestamp},v1={hex(signature)}"
```

在你的端進行驗證：

1. 讀取 `Tuist-Signature` 標頭，並將其拆分為 `t=`（時間戳記）和 `v1=`（十六進位摘要）部分。
2. 如果時間戳記超過 **5 分鐘** 與伺服器目前時間的差距。這 *限制了* 重播視窗，但並未完全關閉它 - 請搭配下方的冪等性機制。
3. 重新計算 `HMAC-SHA256(signing_secret, "{timestamp}.{raw_body}")` 並以 **固定時間**.
4. 根據 payload 的 `id`（也顯示為 `Tuist-Event-Id` 標頭）對傳遞進行去重。該 ID 在重試時是穩定的，因此儲存已處理的 ID 可以防止擷取的請求在容錯視窗內被重播，並避免在重試時重複處理。

> [!IMPORTANT] 使用原始 BODY
> 簽章是根據 Tuist 傳送的位元組計算得出的。如果你的 Web 框架在驗證前重新解析並重新序列化 JSON，摘要將不相符。請擷取原始請求體（例如 Rack 中的 `request.body.read`，或 Express 中的原始 `Buffer`），並將其傳遞給驗證器。

Node.js 中的參考驗證器 - 將相同的四個步驟（解析標頭、檢查時間戳記偏移、重新計算 HMAC、以固定時間比較）轉換為你的接收器所使用的任何語言：

```javascript
import crypto from "node:crypto";

function verifyTuistSignature(rawBody, header, secret, toleranceSeconds = 300) {
  const parts = Object.fromEntries(
    header.split(",").map((kv) => kv.split("=", 2))
  );
  const timestamp = Number(parts.t);
  const signature = parts.v1;
  if (!timestamp || !signature) return false;

  const drift = Math.abs(Math.floor(Date.now() / 1000) - timestamp);
  if (drift > toleranceSeconds) return false;

  const expected = crypto
    .createHmac("sha256", secret)
    .update(`${timestamp}.${rawBody}`)
    .digest("hex");

  const a = Buffer.from(expected, "hex");
  const b = Buffer.from(signature, "hex");
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
```

## 重試 {#retries}

Tuist 會重試任何回傳非 `2xx` 狀態、逾時或連線失敗的傳遞。排程是固定的：

| 嘗試次數 | 傳送前等待時間 |
| ------- | ------------------- |
| 1       | (立即)         |
| 2       | 1 分鐘            |
| 3       | 5 分鐘           |
| 4       | 30 分鐘          |
| 5       | 2 小時             |
| 6       | 8 小時             |
| 7       | 24 小時            |

當你的端點以秒為單位回傳帶有 `Retry-After` 標頭的 `429 Too Many Requests` 時，Tuist 會等待該段時間（最多 10 分鐘，若無標頭則為 1 分鐘）後再重試，且該等待時間不計入七次嘗試中。在 30 次此類等待後，`429` 回應將遵循上述排程。

第七次嘗試失敗後，該傳遞將被永久標記為失敗。由於每次嘗試都使用傳送時的時間戳記進行簽章，你的重播保護視窗在重試時仍然適用 - 你無需擴大它。

## 檢查傳遞 {#inspect-deliveries}

從以下位置開啟端點： **Webhooks** 頁面以查看其傳遞歷史紀錄。詳細頁面會顯示：

- 一個 **摘要卡片** ，包含目標 URL、遮罩處理後的簽名密鑰、訂閱的事件與建立日期。
- 一個 **傳遞圖表** ，顯示所選時間範圍內的累計總數與失敗次數。
- 一個 **事件表格** ，可依據狀態、事件類型或事件 ID 進行篩選。

![顯示摘要卡片與事件傳遞圖表的 Webhook 端點詳細頁面](/images/guides/integrations/webhooks/endpoint-detail.png)

點擊事件以查看該次嘗試的完整請求與回應，包括 Tuist 傳送的確切 payload、標頭、上游狀態碼與回應主體。這與你的伺服器所看到的資料相同，是除錯簽章驗證不符或上游 5xx 錯誤的最快方式。

![顯示摘要、請求標頭與主體，以及上游回應的 Webhook 事件詳細頁面](/images/guides/integrations/webhooks/event-detail.png)

傳遞紀錄會無限期保留，以便你在除錯整合時回溯。如果你的下游系統需要持久副本 (例如為了合規)，請在傳遞到達時將其擷取到你自己的基礎設施中。

## 輪換或刪除端點 {#rotate-or-delete}

這兩個動作皆位於端點列的垂直選單以及端點的詳細頁面中：

- **輪換密鑰** - 產生新的簽名密鑰並僅顯示一次。現有消費者在更新前會驗證失敗，因此請將輪換與部署一併規劃。
- **刪除端點** - 移除端點並停止傳遞。已記錄的傳遞嘗試會保留至標準保留期限屆滿。

## 安全性注意事項 {#security}

- 端點 URL 必須為 HTTPS。Tuist 拒絕傳遞至純文字目的地。
- Tuist 會在每次傳遞前解析目的地主機名稱，並拒絕 loopback、RFC1918、link-local、ULA 及雲端中繼資料位址 (`169.254.169.254`, `fd00::/8` 等)。這可防止設定錯誤的 Webhook 被用來掃描或攻擊執行 Tuist 伺服器的主機。
- 端點 URL 與簽名密鑰採用靜態加密。它們會作為 bearer 憑證從 GDPR/CCPA 資料匯出中排除。
- 簽名密鑰僅會顯示一次。請將其視為密碼：將其儲存在你的密鑰管理器中，而不是儲存庫中。
