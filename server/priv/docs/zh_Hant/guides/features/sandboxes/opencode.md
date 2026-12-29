---
{
  "title": "OpenCode",
  "titleTemplate": ":title · 沙箱 · 功能 · 指南 · Tuist",
  "description": "在 Linux 或配備 Xcode 的 macOS 上的 Tuist 沙箱中執行 OpenCode 的程式碼工具。"
}
---
# OpenCode {#opencode}

使用 Tuist <.localized_link href="/guides/features/sandboxes">沙箱</.localized_link> 作為 [OpenCode](https://opencode.ai)。OpenCode 會將其介面、對話和模型憑證保留在你的本機上。它的程式碼工具會在沙箱中讀取、編輯和搜尋檔案並執行指令，無論是在 Linux 或 macOS 上。大多數專案請使用 Linux 沙箱；若要從任何機器建置、測試和執行 Apple 平台應用程式，請使用包含 Xcode 和模擬器的 macOS 沙箱。

## 安裝外掛程式 {#install}

此外掛程式適用於 OpenCode 1.18.29 或更新版本以及 OpenCode 2。將 `@tuist/opencode-sandbox` 新增至全域 `~/.config/opencode/opencode.json` 中的外掛程式，或新增至專案的 `opencode.json` 中以僅在該專案中使用沙箱。

在 OpenCode 2 上：

```json
{
  "plugins": [{ "package": "@tuist/opencode-sandbox" }]
}
```

在 OpenCode 1 上：

```json
{
  "plugin": ["@tuist/opencode-sandbox"]
}
```

啟動 OpenCode 並要求它執行 `uname -a`。第一次工具呼叫會建立 Linux 沙箱，這需要幾秒鐘的時間。

若要預設使用 macOS 沙箱，請設定 `platform` 選項。它們最多需要一分鐘的時間來啟動。

```json
{
  "plugins": [
    { "package": "@tuist/opencode-sandbox", "options": { "platform": "macos" } }
  ]
}
```

在 OpenCode 1 上，條目為 `["@tuist/opencode-sandbox", { "platform": "macos" }]`。無論哪種方式，`/tuist-sandbox macos` 或 `/tuist-sandbox linux` 都可以切換單一工作階段。

## 登入 {#sign-in}

此外掛程式的驗證方式與 Tuist CLI 相同：

- **從 OpenCode 登入。** 如果你已執行 `tuist auth login`，OpenCode 會使用該工作階段並重新整理它，而不會與 CLI 衝突。否則，第一次工具呼叫會開啟瀏覽器進行登入。OpenCode 2 會在工作階段中顯示登入提示，包含連結和需要驗證的代碼，關閉提示則取消登入。OpenCode 1 會在通知和工具標題中顯示代碼。在 OpenCode 2 上，`/tuist-login` 可提前登入。此工作階段與 Tuist CLI 共用，因此你只需登入一次即可同時用於兩者。
- **使用帳戶權杖。** 對於 CI，請建立具有 `account:sandboxes:write` 範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>，並將 `TUIST_TOKEN` 設定為該權杖，將 `TUIST_ACCOUNT_HANDLE` 設定為其帳戶。`TUIST_TOKEN` 的優先順序高於儲存的工作階段。

如果你屬於多個組織，OpenCode 2 會詢問哪個帳戶擁有該工作階段的沙箱。在 OpenCode 1 上，或若要跳過此問題，請設定 `account` 選項或 `TUIST_ACCOUNT_HANDLE`.

## 沙箱中執行的內容 {#tools}

此外掛程式會將 OpenCode 的內建工具替換為使用沙箱的版本：`read`, `write`, `edit`, `glob`, `grep` 和所有環境中的 shell，加上 OpenCode 2 上的 `patch`，以及 `apply_patch`, OpenCode 1 上的 `multiedit` 和 `list`。子代理會使用其父工作階段的沙箱。OpenCode 本身、網頁擷取、技能和 MCP 伺服器仍在本機上執行。

你的本機簽出不會被掛接。使用 `repository` 選項來啟動已簽出已連線 GitHub 儲存庫的 macOS 沙箱，或讓 OpenCode 在沙箱中複製它。

## 切換或恢復沙箱 {#switch}

每個 OpenCode 工作階段都會保留自己的沙箱。當你稍後繼續工作階段時，外掛程式會重新連線到相同的沙箱，如果它已暫停則會恢復它。外掛程式會在 15 分鐘沒有工具呼叫以及 OpenCode 結束時暫停其建立的沙箱，從而保留其檔案。

執行 `/tuist-sandbox` 來選擇工作階段的沙箱。在 OpenCode 2 上，它會開啟一個選擇器，包含目前沙箱、新的 macOS 或 Linux 沙箱、你帳戶最近的沙箱，以及任何沙箱 ID 的欄位。在 OpenCode 1 上，代理會列出相同的選項並詢問你要使用哪一個。你也可以使用 `/tuist-sandbox macos` 跳過選擇器, `/tuist-sandbox linux` 或 `/tuist-sandbox <id>`。外掛程式只會中斷你附加的沙箱的連線，且永遠不會暫停它們。

## 模擬器 {#simulators}

在 macOS 沙箱中，代理會使用 `sim_boot` 驅動 iOS、iPadOS、tvOS、watchOS 和 visionOS 模擬器, `sim_screenshot`, `sim_describe` (輔助使用樹狀結構)、`sim_tap`, `sim_swipe`, `sim_type`, `sim_button` 和 `sim_launch`. `sim_boot` 接受裝置名稱，例如 `Apple TV 4K (3rd generation)` 或 `Apple Vision Pro`，並在其平台的最新執行環境上啟動它。若未指定，則啟動最新的 Pro iPhone。截圖會以圖片形式傳遞給模型。模擬器工具需要 macOS 沙箱；在 Linux 沙箱中，它們會要求你切換。

OpenCode 的終端介面無法繪製模擬器，因此 `sim_boot` 會傳回一個連結，讓你在瀏覽器中即時顯示模擬器，你也可以在瀏覽器中點擊和輸入。該連結指向你本機上的連接埠，Tuist API 會將其轉送至沙箱，並在 OpenCode 執行時有效。執行 `/tuist-sim` 來啟動模擬器並取得其連結。將 `simulatorView` 選項設定為 `false` 以關閉該連結。

## 選項 {#options}

| 選項 | 環境變數 | 用途 |
| --- | --- | --- |
| `platform` | `TUIST_SANDBOX_PLATFORM` | 新沙箱的 `macos` 或 `linux`。預設為 Linux。 |
| `account` | `TUIST_ACCOUNT_HANDLE` | 擁有沙箱的 Tuist 帳戶。 |
| `xcodeVersion` | `TUIST_SANDBOX_XCODE_VERSION` | macOS 沙箱的確切 Xcode 版本，例如 `26.1.1`. |
| `repository` | | 已連結的 GitHub 儲存庫，例如 `acme/app`，在 macOS 沙箱中簽出至 `~/work/app` |
| `sandboxId` | `TUIST_SANDBOX_ID` | 將新工作階段附加至此沙箱，而非建立新沙箱 |
| `cwd` | `TUIST_SANDBOX_CWD` | 沙箱中的工作目錄 |
| `idleMinutes` | | 沙箱建立後，若無工具呼叫則暫停的閒置分鐘數。預設為 15；設為 `0` 則保持執行 |
| `simulatorView` | | `sim_boot` 是否傳回即時檢視連結。預設為 `true`. |

環境變數優先於選項
