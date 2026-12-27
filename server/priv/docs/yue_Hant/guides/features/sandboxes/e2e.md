---
{
  "title": "e2e",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "喺 Tuist Mac sandbox 嘅遠端 iOS 模擬器上，從 Linux 或 macOS 執行 e2e 測試同 agent 驅動嘅 iOS 檢查。"
}
---
# e2e {#e2e}

執行 [e2e](https://e2e.com/docs) 從 Linux 或 macOS 工作站或 CI runner 執行，同時你嘅 iOS App 喺 Tuist <.localized_link href="/guides/features/sandboxes">Mac sandbox</.localized_link> 嘅模擬器上運行。將同一個 target 用於自動化測試，以及需要透過 e2e 嘅 MCP server 檢查、點擊或擷取 App 嘅 agent。

## 安裝同認證 {#install}

你需要 Node.js 22.22.3 或以上（22.x 系列），或者 Node.js 24.8 或以上，以及喺 `PATH` 中提供 `tuist sandbox port-forward` 嘅 Tuist CLI.

```bash
npm install -D @tuist/e2e@^0.1.0 @e2e-dev/mobile@^0.13.1 e2e@^0.26.1

tuist auth login
export TUIST_ACCOUNT_HANDLE=my-account
```

喺 CI 中，請使用儲存咗嘅 <.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link> 設定 `TUIST_TOKEN`，並賦予 `account:sandboxes:write` 權限，而唔係互動式登入。

## 喺 iOS 執行測試 {#test}

建立 `e2e.config.ts`，設定一個會開啟模擬器「設定」App 嘅 iOS target：

```ts
import { mobile } from "@e2e-dev/mobile"
import { tuistSimulators } from "@tuist/e2e"

export default {
  workers: 1,
  cleanupTimeout: 60_000,
  targets: [{
    name: "ios",
    engine: mobile({ platform: "ios", device: tuistSimulators() }),
    app: { bundleId: "com.apple.Preferences" },
  }],
}
```

將呢個 smoke test 儲存為 `tests/settings.e2e.ts`:

```ts
import { test } from "@e2e-dev/mobile"
import { expect } from "e2e"

test("opens iOS Settings", async ({ app, device }) => {
  await app.open()
  expect((await device.foregroundApp()).bundleId).toBe("com.apple.Preferences")
  await app.screenshot()
})
```

```bash
npx e2e run --target ios
```

若要測試你自己嘅 App，請將 `app` 替換為 `{ appPath: "./artifacts/MyApp.app" }`。首先為 Apple silicon iOS 模擬器編譯 App。adapter 會安裝 `.app` bundle；佢唔會編譯 App 或安裝為實體裝置編譯嘅 `.ipa`。

## 讓 agent 存取模擬器 {#mcp}

喺你嘅 agent 中將 `npx e2e mcp --target ios` 註冊為 stdio MCP server，並將其工作目錄設定為包含 `e2e.config.ts` 嘅資料夾。要求 agent 開啟 `ios` session，觀察 App、點擊可見嘅控制項並截圖。完成後關閉 session。

## 模擬器同 sandbox 生命週期 {#lifecycle}

adapter 預設使用 Xcode 26.6、iOS 26.5 同 iPhone 17 Pro。若要更改，請傳遞 `xcode`, `runtime` 同 `device` 到 `tuistSimulators()`，並提供相容嘅 Xcode 版本、CoreSimulator runtime 同裝置類型識別碼。

每個 worker 或 MCP session 都會分配一個計費嘅 Mac sandbox，並透過驗證隧道連接。adapter 會喺 teardown 時刪除 sandbox。如果 client 喺清理前退出，sandbox 會有 30 分鐘嘅執行時間限制。adapter 僅支援 iOS 模擬器。
