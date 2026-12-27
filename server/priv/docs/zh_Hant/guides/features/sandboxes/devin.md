---
{
  "title": "Devin",
  "titleTemplate": ":title · 沙箱 · 功能 · 指南 · Tuist",
  "description": "在 Tuist macOS 和 Linux 沙箱上執行 Devin 工作階段，讓 Devin 能夠使用 Xcode 建置和測試 Apple 應用程式。"
}
---
# Devin {#devin}

執行 [Devin](https://devin.ai) 在 Tuist <.localized_link href="/guides/features/sandboxes">沙箱</.localized_link>上執行工作階段。Devin 會持續執行代理迴圈：規劃、上下文和推論皆保留在 Devin 的雲端中。每個工作階段的 Shell 指令、檔案編輯、儲存庫存取、建置和測試執行都在其專屬的 Tuist 沙箱中進行，支援 macOS 或 Linux。在 macOS 上，Devin 會使用 Xcode 和 iOS 模擬器來建置和測試你的 Apple 應用程式。

此整合使用 [Devin Outposts](https://docs.devin.ai/cloud/outposts/overview)。你只需將 Devin 連線至你的 Tuist 帳戶一次，其餘交由 Tuist 處理：當有人在你的 Outpost 上啟動工作階段時，Tuist 會為其建立沙箱，並在內部執行 Devin 專屬的工作程式，讓 Devin 的工具（包含編輯器）能直接操作沙箱內的檔案。當工作階段進入休眠狀態時，沙箱會暫停並保留檔案；當工作階段結束時，沙箱會被刪除，確保每個工作階段都從乾淨的環境開始，且結束後不會有任何程式繼續執行。你無需託管任何基礎設施。

## 需求 {#requirements}

- 具備 Outposts 功能的 Devin 帳戶：Pro、Max 和 Teams 帳戶皆支援此功能。在 Dedicated Tenant 部署中，由你的 Devin 帳戶團隊負責啟用。
- 具備沙箱功能的 Tuist 帳戶，以及該帳戶的管理員權限以連線 Devin。

## 1. 建立服務使用者 {#service-user}

在 Devin 中，開啟 **設定 → Devin API → 服務使用者** 並建立一個角色具備 **Outposts write** 權限。複製其以 `cog_` 開頭的權杖。個人 API 金鑰無法使用。

## 2. 將 Devin 連線至 Tuist {#connect}

在 Tuist 中，開啟你帳戶的 **設定 → 整合**, 點擊 **連線** Devin 卡片上的按鈕，並貼上權杖。

Tuist 會在儲存任何內容前向 Devin 驗證權杖，因此錯誤的權杖會在此處失敗。它會加密儲存權杖且不再顯示。接著，它會在你的 Devin 帳戶中建立兩個 Outpost，若已存在則會重複使用：

| Outpost | 執行工作階段於 |
| --- | --- |
| `tuist-macos` | 具備 Xcode 的 macOS、8 vCPU、8 GiB RAM、30 GB 工作區 |
| `tuist-linux` | Linux、4 GiB RAM、10 GB 工作區 |

Tuist 提供服務後，卡片上會列出這兩個 Outpost。一個 Tuist 帳戶服務一個 Devin 帳戶，反之亦然。任何能在該 Devin 帳戶中啟動工作階段的人，都會在連線的 Tuist 帳戶上執行並由其計費。若要停止，請點擊 **中斷連線** 卡片上的按鈕：Tuist 會刪除執行中及休眠中工作階段的沙箱。若要切換至其他 Devin 帳戶，請先中斷連線。

你也可以透過 API 進行連線。以 Tuist 帳戶管理員身分使用 `tuist auth login` 進行驗證，然後傳送權杖：

```bash
export TUIST_TOKEN=$(tuist auth token)
curl -X PUT "https://tuist.dev/api/accounts/my-org/sandboxes/devin-integration" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "api_token": "<service user token>" }'
```

## 3. 執行工作階段 {#run}

在 Devin 中，開啟新工作階段，點擊 **設定**, 展開 **虛擬環境** 並選擇 **tuist-macos** 或 **tuist-linux**. 在傳送任務前請先選取：工作階段之後無法移至其他環境。請指派任務給 Devin，例如：

```text
Build the app for the iOS Simulator and run its unit tests.
```

從 Slack 中，使用 `!outpost` 命名前哨站:

```text
@Devin !outpost tuist-macos run the snapshot tests and fix the ones that fail
```

若要預設在 Tuist 上執行新工作階段，Devin 管理員需在以下位置選取前哨站： **設定 → Devin → 預設平台**.

## 代理程式可進行連接 {#agents}

連線至 <.localized_link href="/guides/features/agentic-coding/mcp#devin">Tuist MCP 伺服器</.localized_link> 的代理程式可以透過 `connect_devin` 為您連接 Devin、使用 `get_devin_integration` 檢查連線狀態，並使用 `disconnect_devin` 中斷連線。系統仍會要求您提供服務使用者權杖，因為只有 Devin 管理員才能建立該權杖。

## Tuist 登入 {#tuist-login}

工作階段會自動登入已連線的 Tuist 帳號，因此會使用您帳號的<.localized_link href="/guides/features/cache">快取</.localized_link>，並像 CI 一樣回報建置與測試執行。當 Tuist CLI 或 Gradle 外掛程式未登入時，它會將工作階段的 Devin 身分交換為 Tuist 工作階段。該工作階段可取得 CI 存取帳號專案的權限，但無法建立沙箱或啟動遠端建置。請參閱 <.localized_link href="/guides/server/authentication#devin-sessions">Devin 工作階段</.localized_link>.

## 網路政策 {#network-policy}

當 Devin 的 [安全性設定檔](https://docs.devin.ai/product-guides/security-profiles) 限制工作階段的網路時，Tuist 會在該工作階段的 Linux 沙箱上強制執行其允許清單。此允許清單會取代你的 Tuist 帳號為 Devin 選擇的<.localized_link href="/guides/features/sandboxes#egress-agents">出口政策</.localized_link>；若工作階段未設定，則會套用該政策或帳號的預設值。沙箱也始終能連線至 Devin 工作節點所需的 `*.devin.ai` 以及 Tuist。

- **它會在工作階段啟動及每次喚醒時套用。** 你在工作階段執行期間核准的目的地，會在下次喚醒時開放。沒有設定限制的工作階段在喚醒時，會保留其原有的允許清單。
- **名稱必須完全相符或以 `*.` 開頭.** `*.example.com` 也會允許 `example.com`。其他位置包含 `*` 的項目（例如 `api-*.example.com`）仍會被封鎖，且工作階段會顯示這些項目。
- **macOS 工作階段尚未受到限制。** 它們啟動時具有開放的網際網路存取權限，且工作階段會顯示此狀態。

## 選項 {#options}

透過 API 連線時，請將這些與權杖一起傳送：

| 欄位 | 說明 |
| --- | --- |
| `xcode_version` | `tuist-macos` 工作階段所使用的 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> |
| `max_sessions` | 同時執行的工作階段數量，1 到 100；預設為 10。 |

`GET /api/accounts/my-org/sandboxes/devin-integration` 會顯示連線狀態。當 Tuist 無法連線至 Devin 或 Devin 拒絕權杖時（例如在刪除服務使用者之後），會顯示 `last_error`。`DELETE /api/accounts/my-org/sandboxes/devin-integration` 會中斷 Devin 連線並刪除其工作階段的沙箱。

## 運作方式 {#how-it-works}

Devin 負責編排：代理程式迴圈、規劃、內容管理與推論。Tuist 負責執行：Shell 指令、檔案編輯、儲存庫存取、建置與測試執行皆在沙箱中進行。Tuist 會遵循 Devin 的 [編排合約](https://docs.devin.ai/cloud/outposts/orchestration):

1. Tuist 會監控您的前哨站，並在幾秒內接管每個新工作階段。
2. 對於每個接管的工作階段，Tuist 會在前哨站平台上建立沙箱，或將沙箱及其檔案歸還給恢復的工作階段。
3. Tuist 會在沙箱中下載 Devin 的 worker `devin-remote`、檢查其總和檢查碼，並從 `~/devin` 啟動它，Devin 會在此處複製工作階段的儲存庫。該 worker 會開啟至 Devin 的出站連線，因此沙箱不需要公開位址。沙箱只會取得服務其自身工作階段的權杖，永遠不會取得服務使用者的權杖。
4. 當工作階段運作時，Tuist 會保持沙箱存活。當 Devin 將工作階段置於休眠狀態時，Tuist 會暫停沙箱；當工作階段結束時，Tuist 會將其刪除。
5. 如果 Tuist 無法建立沙箱（例如沒有可用的 Mac），它會將工作階段交還給 Devin 的佇列，在工作階段中以橫幅顯示原因，並在大約一分鐘後重試。

只有 Tuist 帳號的管理員可以進入這些沙箱，因為沙箱內存有該工作階段的權杖。

## 限制 {#limits}

- 最多可同時執行 `max_sessions` 個工作階段。後續的工作階段會在 Devin 的佇列中等待，直到有工作階段結束。
- Devin 的瀏覽器與電腦使用工具未在沙箱中設定。Devin 透過其 Shell 與編輯器運作，並可使用 `xcrun simctl` 驅動 iOS 模擬器.
- 每個工作階段的沙箱都會像其他沙箱一樣計入您的 Tuist 帳號。請參閱<.localized_link href="/guides/features/sandboxes#pricing">定價</.localized_link>.
