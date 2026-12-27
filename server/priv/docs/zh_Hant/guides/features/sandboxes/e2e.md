---
{
  "title": "e2e",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist Mac 沙盒的遠端 iOS 模擬器上，從 Linux 或 macOS 執行 e2e 測試與代理驅動的 iOS 檢查。"
}
---
# e2e {#e2e}

執行 [e2e](https://e2e.com/docs) 從 Linux 或 macOS 工作站或 CI runner 執行，同時你的 iOS 應用程式在 Tuist <.localized_link href="/guides/features/sandboxes">Mac 沙盒</.localized_link>的模擬器上執行。將相同的 target 用於自動化測試，以及需要透過 e2e 的 MCP 伺服器檢查、點擊或擷取應用程式的代理。

## 安裝與驗證 {#install}

你需要 22.x 系列的 Node.js 22.22.3 或更新版本，或 Node.js 24.8 或更新版本，以及可在 `PATH` 中使用 `tuist sandbox port-forward` 的 Tuist CLI.

```bash
npm install -D @tuist/e2e@^0.1.0 @e2e-dev/mobile@^0.13.1 e2e@^0.26.1

tuist auth login
export TUIST_ACCOUNT_HANDLE=my-account
```

在 CI 中，使用儲存的 <.localized_link href="/guides/server/authentication#account-tokens">帳號權杖</.localized_link>設定 `TUIST_TOKEN`，並具備 `account:sandboxes:write` 範圍，而非進行互動式登入。

## 在 iOS 上執行測試 {#test}

建立 `e2e.config.ts`，包含一個會開啟模擬器「設定」應用程式的 iOS target：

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

將此冒煙測試儲存為 `tests/settings.e2e.ts`:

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

若要測試你自己的應用程式，請將 `app` 替換為 `{ appPath: "./artifacts/MyApp.app" }`。首先為 Apple Silicon iOS 模擬器建置該應用程式。配接器會安裝 `.app` 套件；它不會編譯應用程式，也不會安裝為實體裝置建置的 `.ipa`。

## 讓代理存取模擬器 {#mcp}

在你的代理中將 `npx e2e mcp --target ios` 註冊為 stdio MCP 伺服器，並將其工作目錄設定為包含 `e2e.config.ts` 的資料夾。要求代理開啟 `ios` 工作階段、觀察應用程式、點擊可見的控制項並擷取螢幕截圖。完成後關閉工作階段。

## 模擬器與沙盒生命週期 {#lifecycle}

配接器預設使用 Xcode 26.6、iOS 26.5 和 iPhone 17 Pro。若要變更，請傳遞 `xcode`, `runtime` 和 `device` 至 `tuistSimulators()`，並提供相容的 Xcode 版本以及 CoreSimulator 執行階段與裝置類型識別碼。

每個 worker 或 MCP 工作階段都會配置一個計費的 Mac 沙盒，並透過驗證的隧道連線。配接器會在拆除時刪除沙盒。如果客戶端在清理前退出，沙盒會有 30 分鐘的執行時間限制。配接器僅支援 iOS 模擬器。
