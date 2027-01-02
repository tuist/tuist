---
{
  "title": "Webhooks",
  "titleTemplate": ":title | 整合 | 指南 | Tuist",
  "description": "訂閱 HTTPS 端點接收 Tuist 事件，用簽章 payload 驗證傳送，並從儀表板檢查每次嘗試。"
}
---
# Webhooks {#webhooks}

Webhooks 讓你嘅系統喺 Tuist 內發生變更時即時作出反應。每當發生相關事件——例如觀察到新測試案例、預覽完成上傳、或不穩定測試被修復——Tuist 都會向你訂閱咗該事件類型嘅每個端點發送 HTTP POST 請求。請求主體係一個 JSON 信封，每次傳送都帶有一個簽章標頭，你可以用端點嘅簽名密鑰嚟驗證。

你只需要註冊目標 URL、揀選想要嘅事件，Tuist 就會處理簽章、重試同傳送審計日誌。

## 接收 Webhooks 嘅步驟 {#steps}

你可以透過以下步驟喺你嘅 app 入面開始接收事件通知：

1. [識別事件](#event-types) 你嘅應用程式想要接收嘅事件。
2. [建立 Webhook 端點](#create-an-endpoint) 作為你本地伺服器上嘅 HTTP 端點 (URL)。
3. 透過以下方式處理來自 Tuist 嘅請求： [解析 payload](#payload) 並返回 [2xx 狀態碼](#responding) 令 Tuist 將傳送標記為成功。
4. [驗證簽名](#verify-signature) 每個請求上嘅簽章以證明佢嚟自 Tuist。
5. 使用 [事件日誌](#inspect-deliveries) 喺 Tuist 儀表板入面進行除錯，協助你開發。

## 事件類型 {#event-types}

Tuist 會按事件所描述嘅資源進行分組。信封中嘅 `type` 欄位使用點分隔表示法 (`{resource}.{action}`)——同你喺儀表板訂閱嘅值一樣。

{{webhook_events_table}}

後續會加入更多事件類型。如果你需要我哋尚未發出嘅類型，請話我哋知，我哋會將佢加入目錄中。

## 建立端點 {#create-an-endpoint}

端點係按帳戶設定嘅。開啟 **Webhooks** 喺你嘅帳戶設定入面，點擊 **新增端點**, 並提供：

- **名稱** ——端點喺列表中嘅顯示方式。
- **端點 URL** ——必須使用 `https://`.
- **要監聽嘅事件** ——揀選特定事件，或使用 **全選** 喺群組層級。只有當訂閱嘅事件觸發時，Tuist 先會向端點發送 POST 請求。

![端點列表，顯示兩個 Webhook 端點各自訂閱咗兩個事件](/images/guides/integrations/webhooks/endpoints.png)

當你儲存時，Tuist 會產生一個新嘅簽名密鑰並只顯示一次。請立即將佢複製到你嘅應用程式設定入面——你無法再從儀表板重新取得。如果你唔見咗，請使用 **輪換密鑰** 喺端點嘅動作選單中產生新嘅密鑰。

<img src="/images/guides/integrations/webhooks/create-endpoint.png" alt="The Webhook endpoint creation modal with name, URL, and grouped event-type checkboxes" style="max-width: 500px;" />

## Payload {#payload}

每次 delivery 都係一個單一嘅 JSON object。Envelope 會將特定事件嘅 resource snapshot 包裝喺 metadata 入面，方便你用嚟去重、路由同審計 delivery：

| 欄位     | 描述                                                              |
| --------- | ------------------------------------------------------------------------ |
| `id`      | 呢個 delivery 獨有嘅 UUID。當重試觸發時，用佢嚟去重。 |
| `type`    | 以點分隔嘅 event type，例如 `test_case.updated`.                         |
| `created` | Tuist 將 delivery 加入佇列嘅 Unix timestamp (秒)。           |
| `object`  | Resource snapshot。結構取決於 event type。              |

每個 event type 嘅準確 payload schema 記錄喺 [Tuist API reference](https://tuist.dev/api/docs#section/Webhook-events) 嘅 **Webhook events** — 每個 event 都有對應嘅 `WebhookXxxEvent` schema 喺 `components.schemas` 底下，你可以喺 code generator 入面 `$ref` 佢。

`test_case.updated` payload 亦會攜帶一個 `events` 陣列，列出導致寫入嘅狀態變更（`marked_flaky`, `muted`, `unskipped`, …). `actor_user_id` 識別作出人手編輯嘅用戶，即使佢嘅舊版帳戶 ID（`actor_id`）為 null 亦一樣。較舊嘅伺服器可能會省略 `actor_user_id`. `alert_id` 識別觸發變更嘅自動化警示。

Test case snapshots 包括 `account_handle`, `project_handle`，以及儀表板中測試案例嘅 `url`。

### 項目事件 {#project-events}

直接訂閱呢啲事件，即可接收帳戶內所有項目嘅通知，無需建立自動化。每個 `object` 都包含 `project_id`.

- `build.failed` 包含 `build_system`, `build_id`（Bazel 嘅調用 ID）、`is_ci` 同 `git_branch`.
- `test_run.failed` 包含 `test_run_id`, `is_ci` 同 `git_branch`.
- `preview.published` 包含 `preview_id`。同 `preview.created`（Tuist 建立預覽記錄時觸發）唔同，呢個事件會等上傳完成先觸發。來自遠端建置嘅私人上傳唔會發送呢個事件。

透過網絡信任且未提供憑證所回報嘅建置同測試失敗，唔會發送 Webhook。未知分支會顯示為空字串。

### 自動化事件 {#automation-events}

要接收特定規則嘅事件，請訂閱 `automation.triggered` 或 `automation.recovered`。喺 <.localized_link href="/guides/features/automations">Automations</.localized_link> 中，勾選以下項目 **位置** 並新增 **action 將 endpoint 作為目標，加入 automation 嘅 trigger 或 recovery actions 入面，喺 project 嘅** 嘅 **內容** 或 **復原**, 。帳戶中訂閱咗對應事件嘅端點先會顯示。一次性事件例如 **預覽已發佈** 冇復原動作。

`automation` 欄位包含自動化嘅 `id`, `name` 同 `monitor_type`。`object` 包含測試案例快照、上面列出嘅項目事件欄位，或者被監控指標嘅 `project_id`, `category`, `current`, `previous`, `deviation` 同條件設定。<.localized_link href="/guides/integrations/amp">Amp</.localized_link> 會利用呢啲事件，喺測試變得不穩定時喚醒執行緒。

針對 **開支**, 請選擇 `automation.triggered`。此規則涵蓋整個組織，並冇項目或復原動作。其 `object` 包含 `account_name`, `product`, `measure` (`actual` 或 `projected`), `amount_cents`, `threshold_cents`,  `currency` (USD)、`period_start` 同 `period_end`.

### Snapshot 事件 {#snapshot-events}

`snapshot.changed` 會喺項目預設分支嘅 commit 相比上一個包含 <.localized_link href="/guides/features/snapshots">snapshots</.localized_link> 嘅預設分支 commit，修改或移除咗 snapshot 時發送，無論 pull request 有冇經過 review。單純新增 snapshot 唔會觸發此事件，而且佢永遠唔會導致 CI 失敗。一個事件會涵蓋該 commit 嘅所有 sets、shards 同 reruns：Tuist 會喺你嘅 CI 執行 `tuist coverage complete` 時發送，或者喺冇執行嘅情況下，喺最後一次結果產生後五分鐘發送。幾個鐘頭後重新執行 CI 可能會再次發送此事件，因此請使用 `git_commit_sha` 嚟識別你已經處理過嘅 commit。

`object` 包含 `account_handle` 同 `project_handle`、用作比較嘅 `git_commit_sha` 同 `previous_commit_sha`、指向 dashboard 中該 commit 嘅 `url`，以及首 100 個已變更嘅 `images`。當 commit message 帶有 `Amp-Thread-ID` trailer 且項目已連接至其 GitHub repository 時，`amp_thread_id` 同 `amp_thread_url` 會指明作出變更嘅 Amp thread，方便你嘅 receiver 將事件轉發至該處。

### 請求標頭 {#request-headers}

Header

| 說明              | 描述                                                                                   |
| ------------------- | --------------------------------------------------------------------------------------------- |
| `Content-Type`      | 永遠為 `application/json`.                                                                    |
| `User-Agent`        | `Tuist-Webhooks/1.0`.                                                                         |
| `Tuist-Event-Id`    | 同內文中嘅 `id` 相同嘅 UUID — 如果你喺解析負載之前記錄標頭，會比較方便。     |
| `Tuist-Event-Type`  | 同內文中嘅 `type` 相同嘅字串。                                                            |
| `Tuist-Signature`   | HMAC-SHA256 簽章，格式為 `t={timestamp},v1={hex_digest}` — 請參閱下文。          |
| `Idempotency-Key`   | 同 `id` 相同嘅 UUID。將請求排隊嘅接收器可以使用佢嚟識別重試。             |

## 回應 webhook {#responding}

為咗確認送達，你嘅 endpoint 應該返回任何 `2xx` 狀態碼。任何喺 `2xx` 範圍之外嘅情況 — 連同連線失敗同逾時 — 都會被視為送達失敗並重試。Tuist 唔會跟隨 `3xx` 回應，所以請直接喺標準 URL 回應，而唔係重新導向。

快速 **Tuist 最多等待**: 10 秒 **10 秒** 回應。如果你有待處理嘅繁重工作（例如呼叫其他 API、更新資料庫、發送通知），請先接受請求然後異步處理。提早返回亦可以令你喺下游服務短暫變慢時保持韌性。

## 驗證簽名 {#verify-signature}

任何知道你 endpoint URL 嘅人都可以向佢發送 POST 請求。簽名密鑰可以令你嘅伺服器拒絕任何唔係來自 Tuist 嘅請求。

對於每個請求，Tuist 會計算：

```
signed_payload = "{timestamp}.{raw_request_body}"
signature      = HMAC-SHA256(signing_secret, signed_payload)
header         = "t={timestamp},v1={hex(signature)}"
```

喺你嗰邊驗證：

1. 讀取 `Tuist-Signature` 標頭，並將其拆分為 `t=`（時間戳）同 `v1=`（十六進位摘要）部分。
2. 如果時間戳超過 **5 分鐘** 同你伺服器嘅當前時間相差。呢個 *限制* 重放窗口，但並唔係完全關閉佢 - 請配合同下方嘅冪等性。
3. 重新計算 `HMAC-SHA256(signing_secret, "{timestamp}.{raw_body}")` 並以 **固定時間**.
4. 根據 payload `id`（亦顯示為 `Tuist-Event-Id` 標頭）對傳遞進行去重。佢喺重試期間係穩定嘅，所以持久化你已經處理過嘅 ID 可以防止被捕獲嘅請求喺容差窗口內被重放，並保護你喺重試時免受雙重處理。

> [!IMPORTANT] 使用 RAW BODY
> 簽名係根據 Tuist 發送嘅字節計算嘅。如果你嘅 web 框架喺你驗證之前重新解析並重新序列化 JSON，摘要就唔會匹配。捕獲 raw body（例如 Rack 中嘅 `request.body.read`，Express 中嘅 raw `Buffer`）並將其傳遞畀你嘅驗證器。

Node.js 中嘅參考驗證器 - 將相同嘅四個步驟（解析標頭、檢查時間戳漂移、重新計算 HMAC、以固定時間比較）翻譯成你接收器所用嘅任何語言：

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

Tuist 會重試任何返回非 `2xx` 狀態、超時或連接失敗嘅傳遞。時間表係固定嘅：

| 嘗試次數 | 發送前等待 |
| ------- | ------------------- |
| 1       | （即時）         |
| 2       | 1 分鐘            |
| 3       | 5 分鐘           |
| 4       | 30 分鐘          |
| 5       | 2 小時             |
| 6       | 8 小時             |
| 7       | 24 小時            |

當你嘅 endpoint 以秒為單位嘅 `Retry-After` 標頭回應 `429 Too Many Requests` 時，Tuist 會等待咁耐（最長 10 分鐘，如果冇標頭則為 1 分鐘）然後再試，而呢段等待時間唔會計入七次嘗試之中。喺 30 次此類等待之後，`429` 回應會遵循上方嘅時間表。

喺第七次嘗試失敗後，傳遞會被永久標記為失敗。因為每次嘗試都係以發送時嘅時間戳簽名嘅，所以你嘅重放保護窗口喺重試時仍然適用 - 你唔需要擴大佢。

## 檢查傳遞 {#inspect-deliveries}

從 **Webhooks** 頁面以查看其傳遞歷史。詳情頁面會顯示：

- 一個 **摘要卡片** ，包含目標 URL、遮罩的簽名密鑰、訂閱的事件以及建立日期。
- 一個 **傳遞圖表** ，包含所選時間範圍內的累計總數和失敗次數。
- 一個 **事件表格** ，你可以按狀態、事件類型或事件 ID 進行篩選。

![顯示摘要卡片和事件傳遞圖表的 Webhook 端點詳情頁面](/images/guides/integrations/webhooks/endpoint-detail.png)

點擊事件以查看該次嘗試的完整請求和回應——Tuist 發送的確切 payload、標頭、上游狀態碼和回應主體。這與你的伺服器看到的數據相同，是調試簽名驗證不匹配或 5xx 上游錯誤的最快方法。

![顯示摘要、請求標頭和主體以及上游回應的 Webhook 事件詳情頁面](/images/guides/integrations/webhooks/event-detail.png)

傳遞記錄會無限期保留，以便你在調試整合時進行回溯。如果你的下游系統需要持久副本（例如為了合規），請在傳遞到達時將其捕獲到你自己的基礎設施中。

## 輪換或刪除端點 {#rotate-or-delete}

這兩個操作都位於端點行的三點選單和端點的詳情頁面中：

- **輪換密鑰** ——生成新的簽名密鑰並僅顯示一次。現有的消費者在你更新它們之前將無法通過驗證，因此請將輪換與部署一併規劃。
- **刪除端點** ——移除端點並停止傳遞。已記錄的傳遞嘗試會保留到標準保留期限屆滿為止。

## 安全注意事項 {#security}

- 端點 URL 必須是 HTTPS。Tuist 拒絕向明文目標傳遞。
- Tuist 會在每次傳遞前解析目標主機名稱，並拒絕環回、RFC1918、鏈接本地、ULA 和雲端元數據位址（`169.254.169.254`, `fd00::/8`、……）。這可防止錯誤配置的 Webhook 被用於掃描或攻擊運行你的 Tuist 伺服器的主機。
- 端點 URL 和簽名密鑰在靜態儲存時會加密。它們作為 bearer 憑證被排除在 GDPR/CCPA 數據匯出之外。
- 簽名密鑰僅顯示一次。請將其視為密碼：將其儲存在你的密鑰管理器中，而不是程式碼庫中。
