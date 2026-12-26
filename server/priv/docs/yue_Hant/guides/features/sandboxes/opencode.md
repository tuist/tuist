---
{
  "title": "OpenCode",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺 Linux 或配備 Xcode 嘅 macOS 上，使用 Tuist 沙盒運行 OpenCode 嘅編程工具。"
}
---
# OpenCode {#opencode}

使用 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>作為 [OpenCode](https://opencode.ai)。OpenCode 會將介面、對話同模型憑證保留喺你嘅機器上。佢嘅編程工具會喺沙盒入面（Linux 或 macOS）讀取、編輯同搜尋檔案，並執行指令。大部分專案建議使用 Linux 沙盒；而 macOS 沙盒內置 Xcode 同模擬器，適合喺任何機器上構建、測試同運行 Apple 平台應用程式。

## 安裝插件 {#install}

呢個插件支援 OpenCode 1.18.29 或之後版本，以及 OpenCode 2。將 `@tuist/opencode-sandbox` 加入全域 `~/.config/opencode/opencode.json` 嘅 plugins 入面，或者加入專案嘅 `opencode.json` 入面，就可以只喺該專案使用沙盒。

喺 OpenCode 2 上：

```json
{
  "plugins": [{ "package": "@tuist/opencode-sandbox" }]
}
```

喺 OpenCode 1 上：

```json
{
  "plugin": ["@tuist/opencode-sandbox"]
}
```

啟動 OpenCode 並要求佢運行 `uname -a`。第一次工具調用會建立一個 Linux 沙盒，需時幾秒。

若要預設使用 macOS 沙盒，請設定 `platform` 選項。啟動需時最多一分鐘。

```json
{
  "plugins": [
    { "package": "@tuist/opencode-sandbox", "options": { "platform": "macos" } }
  ]
}
```

喺 OpenCode 1 上，條目係 `["@tuist/opencode-sandbox", { "platform": "macos" }]`。無論如何，使用 `/tuist-sandbox macos` 或 `/tuist-sandbox linux` 都可以切換單一工作階段。

## 登入 {#sign-in}

插件嘅認證方式同 Tuist CLI 一樣：

- **從 OpenCode 登入。** 如果你執行咗 `tuist auth login`，OpenCode 會使用該工作階段並自動更新，唔會同 CLI 衝突。否則，第一次工具調用會開啟瀏覽器進行登入。OpenCode 2 會喺工作階段顯示登入提示，包含連結同需要核對嘅代碼，關閉提示即取消登入。OpenCode 1 會喺通知同工具標題顯示代碼。喺 OpenCode 2 上，可以提前執行 `/tuist-login` 登入。工作階段同 Tuist CLI 共用，所以只需登入一次。
- **使用帳戶權杖。** 對於 CI，請建立具有 `account:sandboxes:write` 權限嘅<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>，並將 `TUIST_TOKEN` 設定為該權杖，將 `TUIST_ACCOUNT_HANDLE` 設定為其帳戶。`TUIST_TOKEN` 嘅優先級高於儲存嘅工作階段。

如果你屬於多個組織，OpenCode 2 會詢問哪個帳戶擁有該工作階段嘅沙盒。喺 OpenCode 1 上，或者想略過此問題，請設定 `account` 選項或 `TUIST_ACCOUNT_HANDLE`.

## 沙盒中運行嘅內容 {#tools}

插件會將 OpenCode 嘅內建工具替換為使用沙盒嘅版本：`read`, `write`, `edit`, `glob`, `grep` 同 shell 適用於所有地方，加上 OpenCode 2 嘅 `patch`，以及 `apply_patch`, `multiedit` 同 OpenCode 1 嘅 `list`。子代理使用其父工作階段嘅沙盒。OpenCode 本身、網頁抓取、技能同 MCP 伺服器仍然喺你嘅機器上運行。

你嘅本機檢出不會被掛載。使用 `repository` 選項啟動已檢出連接 GitHub 儲存庫嘅 macOS 沙盒，或者讓 OpenCode 喺沙盒中複製佢。

## 切換或恢復沙盒 {#switch}

每個 OpenCode 工作階段都會保留自己嘅沙盒。當你稍後繼續工作階段時，插件會重新連接同一個沙盒，如果佢被暫停咗就會恢復。如果 15 分鐘內冇工具調用，或者 OpenCode 退出，插件會暫停佢建立嘅沙盒，從而保留入面嘅檔案。

執行 `/tuist-sandbox` 嚟選擇工作階段嘅沙盒。喺 OpenCode 2 上，佢會開啟一個選擇器，顯示目前沙盒、新嘅 macOS 或 Linux 沙盒、你帳戶最近嘅沙盒，以及輸入任何沙盒 ID 嘅欄位。喺 OpenCode 1 上，代理會列出相同嘅選項並詢問你要用邊個。你亦可以用 `/tuist-sandbox macos` 略過選擇器, `/tuist-sandbox linux` 或 `/tuist-sandbox <id>`。插件只會斷開你附加嘅沙盒連接，永遠唔會暫停佢哋。

## 模擬器 {#simulators}

喺 macOS 沙盒中，代理使用 `sim_boot` 驅動 iOS、iPadOS、tvOS、watchOS 同 visionOS 模擬器, `sim_screenshot`, `sim_describe`（無障礙樹狀結構）、`sim_tap`, `sim_swipe`, `sim_type`, `sim_button` 同 `sim_launch`. `sim_boot` 需要設備名稱，例如 `Apple TV 4K (3rd generation)` 或 `Apple Vision Pro`，並喺其平台最新嘅運行環境上啟動佢。如果冇指定，佢會啟動最新嘅 Pro iPhone。截圖會以圖片形式傳送俾模型。模擬器工具需要 macOS 沙盒；喺 Linux 沙盒中，佢哋會要求你切換。

OpenCode 嘅終端介面無法繪製模擬器，所以 `sim_boot` 會返回一個連結，喺你嘅瀏覽器中即時顯示，你亦可以喺嗰度點擊同輸入。該連結指向你機器上嘅一個端口，Tuist API 會將其轉發到沙盒，並喺 OpenCode 運行時有效。執行 `/tuist-sim` 啟動模擬器並獲取其連結。將 `simulatorView` 選項設定為 `false` 可以關閉該連結。

## 選項 {#options}

| 選項 | 環境變數 | 用途 |
| --- | --- | --- |
| `platform` | `TUIST_SANDBOX_PLATFORM` | 新沙盒使用 `macos` 或 `linux`。預設為 Linux。 |
| `account` | `TUIST_ACCOUNT_HANDLE` | 擁有沙盒嘅 Tuist 帳戶。 |
| `xcodeVersion` | `TUIST_SANDBOX_XCODE_VERSION` | macOS sandbox 嘅確實 Xcode 版本，例如 `26.1.1`. |
| `repository` | | 已連接嘅 GitHub repository，例如 `acme/app`，喺 macOS sandbox 入面 checkout 到 `~/work/app`。 |
| `sandboxId` | `TUIST_SANDBOX_ID` | 將新 session 附加到呢個 sandbox，而唔係建立新嘅。 |
| `cwd` | `TUIST_SANDBOX_CWD` | Sandbox 入面嘅工作目錄 |
| `idleMinutes` | | 建立嘅 sandbox 喺幾多分鐘冇 tool call 後會暫停。預設為 15；`0` 會保持佢運行。 |
| `simulatorView` | | `sim_boot` 會唔會返回 live view link。預設為 `true`. |

環境變數優先於選項。
