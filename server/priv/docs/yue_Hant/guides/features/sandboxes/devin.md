---
{
  "title": "Devin",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist macOS 同 Linux 沙盒執行 Devin 工作階段，等 Devin 可以用 Xcode 建構同測試 Apple app。"
}
---
# Devin {#devin}

執行 [Devin](https://devin.ai) 工作階段，喺 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>入面運行。Devin 會持續執行 agent loop：規劃、context 同 inference 都留喺 Devin 嘅雲端。每個工作階段嘅 shell command、檔案編輯、repository 存取、建構同測試執行，都會喺佢自己嘅 Tuist 沙盒入面進行，適用於 macOS 或 Linux。喺 macOS 上，Devin 會用 Xcode 同 iOS Simulator 建構同測試你嘅 Apple app。

呢個整合使用 [Devin Outposts](https://docs.devin.ai/cloud/outposts/overview)。你只需要將 Devin 連接到你嘅 Tuist 帳戶一次，剩下嘅交由 Tuist 處理：當有人喺你嘅 outpost 啟動工作階段時，Tuist 會為佢建立沙盒，並喺入面運行 Devin 自己嘅 worker，等 Devin 嘅工具（包括編輯器）都可以處理沙盒入面嘅檔案。當工作階段休眠時，沙盒會連同檔案暫停；當工作階段結束時，沙盒會被刪除，所以每個工作階段都由乾淨嘅環境開始，之後唔會有嘢繼續運行。你完全唔需要自己 host 任何嘢。

## 要求 {#requirements}

- 設有 Outposts 嘅 Devin 帳戶：Pro、Max 同 Teams 帳戶都具備此功能。喺 Dedicated Tenant 部署中，你嘅 Devin 帳戶團隊會幫你開啟。
- 設有沙盒嘅 Tuist 帳戶，以及該帳戶嘅管理員嚟連接 Devin。

## 1. 建立 service user {#service-user}

喺 Devin 入面，開啟 **Settings → Devin API → Service users** 並建立一個角色具備 **Outposts write** 權限。複製佢嘅 token，開頭係 `cog_`。個人 API key 唔得。

## 2. 將 Devin 連接至 Tuist {#connect}

喺 Tuist 入面，開啟你帳戶嘅 **Settings → Integrations**, 撳 **連接** 喺 Devin 卡片上，然後貼上 token。

Tuist 會喺儲存任何嘢之前同 Devin 核實 token，所以錯嘅 token 會喺呢度失敗。佢會加密儲存 token，並且之後唔會再顯示。然後佢會喺你嘅 Devin 帳戶入面建立兩個 outpost，或者如果已經存在就重用佢哋：

| Outpost | 喺以下環境運行工作階段： |
| --- | --- |
| `tuist-macos` | 配備 Xcode 嘅 macOS，8 vCPU，8 GiB RAM，30 GB workspace |
| `tuist-linux` | Linux，4 GiB RAM，10 GB workspace |

一旦 Tuist 提供服務，卡片就會列出兩個 outpost。一個 Tuist 帳戶服務一個 Devin 帳戶，一個 Devin 帳戶對應一個 Tuist 帳戶。任何可以喺該 Devin 帳戶啟動工作階段嘅人，都會喺連接咗嘅 Tuist 帳戶上運行，並由該 Tuist 帳戶計費。要停止嘅話，請撳 **中斷連接** 喺卡片上：Tuist 會刪除運行中同休眠中工作階段嘅沙盒。要切換去另一個 Devin 帳戶，請先中斷連接。

你亦可以透過 API 連接。以 Tuist 帳戶管理員身份用 `tuist auth login` 驗證，然後發送 token：

```bash
export TUIST_TOKEN=$(tuist auth token)
curl -X PUT "https://tuist.dev/api/accounts/my-org/sandboxes/devin-integration" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "api_token": "<service user token>" }'
```

## 3. 運行工作階段 {#run}

喺 Devin 入面，開啟新工作階段，撳 **設定**, 展開 **虛擬環境** 然後選擇 **tuist-macos** 或 **tuist-linux**. 發送任務前揀好：工作階段之後無法切換到其他環境。交個任務畀 Devin，例如：

```text
Build the app for the iOS Simulator and run its unit tests.
```

喺 Slack 入面，用 `!outpost` 命名 outpost:

```text
@Devin !outpost tuist-macos run the snapshot tests and fix the ones that fail
```

要預設喺 Tuist 執行新工作階段，Devin 管理員要喺以下位置揀選 outpost： **Settings → Devin → Default platform**.

## Agent 可以連接佢 {#agents}

連接到 <.localized_link href="/guides/features/agentic-coding/mcp#devin">Tuist MCP server</.localized_link> 嘅 agent 可以幫你用 `connect_devin` 連接 Devin，用 `get_devin_integration` 檢查連接狀態，同埋用 `disconnect_devin` 中斷連接。佢仍然會問你要 service user token，因為只有 Devin 管理員先可以建立。

## Tuist 登入 {#tuist-login}

工作階段會自動登入已連接嘅 Tuist 帳戶，所以佢哋會使用你帳戶嘅 <.localized_link href="/guides/features/cache">快取</.localized_link>，並像 CI 咁回報 build 同測試執行。當 Tuist CLI 或 Gradle 外掛程式未登入時，佢會用工作階段嘅 Devin 身份交換 Tuist 工作階段。該工作階段會獲得 CI 權限存取帳戶嘅項目，但無法建立 sandbox 或啟動遠端 build。請參閱 <.localized_link href="/guides/server/authentication#devin-sessions">Devin 工作階段</.localized_link>.

## 網絡政策 {#network-policy}

當 Devin [安全設定檔](https://docs.devin.ai/product-guides/security-profiles) 限制工作階段嘅網絡時，Tuist 會喺工作階段嘅 Linux 沙盒執行允許清單。呢個允許清單會取代你 Tuist 帳戶為 Devin 設定嘅<.localized_link href="/guides/features/sandboxes#egress-agents">出站政策</.localized_link>；如果工作階段冇指定，就會採用該政策或帳戶嘅預設值。沙盒亦都可以隨時連線到 `*.devin.ai`，因為 Devin 嘅 worker 同 Tuist 都需要用到。

- **呢個設定會喺工作階段啟動同每次喚醒時套用。** 你喺工作階段運行期間批准嘅目的地，會喺下次喚醒時開放。如果工作階段喺冇任何限制嘅情況下喚醒，就會保留原本嘅允許清單。
- **名稱必須完全相符或者以 `*.` 開頭.** `*.example.com` 亦會允許 `example.com`。如果 `*` 出現喺其他位置，例如 `api-*.example.com`，就會繼續被封鎖，工作階段會顯示邊啲項目被封鎖。
- **macOS 工作階段暫時未受限制。** 佢哋會以開放嘅互聯網存取權限啟動，工作階段亦會顯示呢個狀態。

## 選項 {#options}

透過 API 連接時，將呢啲同 token 一齊發送：

| 欄位 | 描述 |
| --- | --- |
| `xcode_version` | `tuist-macos` 工作階段嘅 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>。 |
| `max_sessions` | 同時執行嘅工作階段數量，1 到 100；預設為 10。 |

`GET /api/accounts/my-org/sandboxes/devin-integration` 會顯示連接狀態。當 Tuist 無法連接 Devin 或 Devin 拒絕 token 時（例如 service user 被刪除後），會顯示 `last_error`。`DELETE /api/accounts/my-org/sandboxes/devin-integration` 會中斷 Devin 連接並刪除其工作階段嘅 sandbox。

## 運作原理 {#how-it-works}

Devin 負責編排：agent 迴圈、規劃、內容管理同推論。Tuist 負責執行：shell 指令、檔案編輯、儲存庫存取、build 同測試執行都喺 sandbox 入面進行。Tuist 會遵循 Devin 嘅 [編排合約](https://docs.devin.ai/cloud/outposts/orchestration):

1. Tuist 會監察你嘅 outpost，並喺幾秒內接收每個新工作階段。
2. 對於每個接收嘅工作階段，Tuist 會喺 outpost 平台建立 sandbox，或者將恢復嘅工作階段連同其檔案返畀佢自己嘅 sandbox。
3. Tuist 會喺 sandbox 入面下載 Devin 嘅 worker `devin-remote`，檢查佢嘅 checksum，然後從 `~/devin` 啟動佢，Devin 會喺嗰度 clone 工作階段嘅儲存庫。Worker 會開啟 outbound 連接至 Devin，所以 sandbox 唔需要公開地址。Sandbox 只會取得服務於自身工作階段嘅 token，永遠唔會取得 service user 嘅 token。
4. 工作階段運作期間，Tuist 會保持 sandbox 活躍。當 Devin 將工作階段休眠時，Tuist 會暫停 sandbox；當工作階段結束時，Tuist 會刪除佢。
5. 如果 Tuist 無法建立 sandbox（例如無 Mac 可用），佢會將工作階段交返畀 Devin 嘅 queue，喺工作階段中以 banner 顯示原因，並喺大約一分鐘後重試。

只有 Tuist 帳戶嘅管理員先可以進入呢啲 sandbox，因為 sandbox 儲存咗工作階段嘅 token。

## 限制 {#limits}

- 最多 `max_sessions` 個工作階段同時執行。之後嘅會喺 Devin 嘅 queue 入面等待，直到有工作階段結束。
- Devin 嘅 browser 同 computer-use 工具喺 sandbox 入面未設定。Devin 透過佢嘅 shell 同 editor 運作，並可以用 `xcrun simctl` 驅動 iOS Simulator。.
- 每個工作階段嘅 sandbox 都同其他 sandbox 咁計入你嘅 Tuist 帳戶。請參閱 <.localized_link href="/guides/features/sandboxes#pricing">定價</.localized_link>.
