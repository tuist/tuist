---
{
  "title": "Pi",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺 Linux 或配備 Xcode 嘅 macOS 上，喺 Tuist 沙盒入面運行 Pi 同 Pi Durable 編碼工具。"
}
---
# Pi {#pi}

將 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 用作 [Pi](https://github.com/earendil-works/pi) 或 [Pi Durable](https://github.com/earendil-works/pi/tree/main/packages/durable)。 Pi 會將對話同模型憑證儲存喺你嘅機器或 worker 上。編碼工具會喺沙盒入面讀取、編輯檔案同運行指令。macOS 沙盒包含 Xcode，所以 Pi 可以喺 Linux 主機上建置同測試 Apple 平台嘅程式碼。

## 設定 Adapter {#setup}

呢個 adapter 需要 Node.js 22.19 或之後嘅版本。佢嘅認證方式同 Tuist CLI 一樣：

- **從 Pi 登入。** 喺 session 入面執行 `/tuist-login`，或者用 `--tuist-login` 啟動 Pi。Pi 會顯示一個短代碼俾你喺瀏覽器入面確認。呢個 session 會同 Tuist CLI 嘅 session 儲存喺一齊，所以用 Pi、`tuist auth login` 或者 `mix tuist.login` 登入，都會一齊登入晒所有工具，而且佢哋會自動更新而唔會衝突。第一次使用 sandbox 嘅時候，Pi 會問你要用邊個帳戶，並記住呢個選擇用喺成個對話入面。
- **使用帳戶 token。** 對於 CI 或者 Pi Durable worker，請建立一個帶有 `account:sandboxes:write` scope 嘅 <.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>，然後將 `TUIST_TOKEN` 設為該 token，並將 `TUIST_ACCOUNT_HANDLE` 設為其帳戶。`TUIST_TOKEN` 嘅優先級高於已儲存嘅 session。

呢個 adapter 唔會將 host 嘅環境變數或憑證傳遞俾 Pi 嘅 remote shell。

## 喺 Mac 沙盒上運行 Pi {#cli}

安裝 Pi 1.9 並確保 npm 上有 `@tuist/pi-sandbox` 0.1.0 或更高版本後，安裝一次 Pi 套件，然後啟動沙盒 session：

```bash
pi install npm:@tuist/pi-sandbox
pi --tuist-login --tuist-sandbox macos
```

登入後就唔使加 `--tuist-login`。叫 Pi 執行 `xcodebuild -version`。佢嘅 `bash`, `read`, `write` 同 `edit` 工具，以及 `!` 同 `!!` shell 指令，都會使用 sandbox。如果要喺 Linux 用，請加 `--tuist-sandbox linux`，或者直接啟動 `pi` 然後用 `/tuist-sandbox` 喺運行時選擇 sandbox。當模型從 sandbox 讀取 PNG、JPEG、GIF 或 WebP 檔案（例如模擬器截圖）時，Pi 會將佢作為圖片傳遞俾模型，並喺支援圖片嘅終端機入面內嵌顯示。

其他 extension 同 MCP 工具仍然可以喺主機上運行。如果只載入呢個 extension 並停用 MCP，請運行：

```bash
pi --no-extensions --no-mcp -e npm:@tuist/pi-sandbox \
  --tuist-sandbox macos
```

## 切換或恢復沙盒 {#switch}

運行 `/tuist-sandbox` 以建立新嘅 Mac 或 Linux 沙盒、重新連線到記住嘅沙盒，或者附加到帳戶中最近嘅沙盒或透過 ID 附加。Pi 會將沙盒 ID 同工作目錄同對話一齊儲存。當你重新開啟對話時，Pi 會喺第一次工具呼叫時重新連線。如果沙盒唔再可用，請使用 `/tuist-sandbox` 選擇另一個。

當你切換或退出時，extension 會暫停佢建立嘅沙盒，並保留佢哋嘅檔案。佢只會中斷你附加嘅沙盒嘅連線。你亦可以喺啟動 Pi 之前設定 `TUIST_SANDBOX_ID` 同 `TUIST_SANDBOX_CWD`。你嘅本機 checkout 唔會被 mount；請使用已經 checkout 咗你 repository 嘅沙盒，或者讓 Pi 喺嗰度 clone 佢。

## 喺沙盒入面運行 Pi Durable 工具 {#durable}

一旦 0.1.0 可用，喺你嘅 Pi Durable app 入面運行 `npm install @tuist/pi-sandbox`。如果想從 source 嘗試，請喺 adapter 目錄入面運行 `npm pack` 並改為安裝 tarball。將沙盒嘅 `env` 連同你嘅 model catalog 同 Durable storage 一齊傳遞俾 `Harness.open`：

```ts
import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context"
import { createRegistry, Harness } from "@earendil-works/pi-durable"
import { CodingTools } from "@earendil-works/pi-durable/tools"
import { createTuistPiSandbox } from "@tuist/pi-sandbox"

const sandbox = await createTuistPiSandbox({ platform: "darwin" })
const registry = createRegistry()
registry.install(CodingTools)

const harness = await Harness.open(storage, {
  models,
  registry,
  env: () => sandbox.env,
}, BACKGROUND_CONTEXT)
```

呢個範例喺 harness 入面嘅所有對話之間共用沙盒。如果要為每個對話提供獨立嘅沙盒，請將沙盒 ID 同工作目錄同該對話一齊儲存，並讓 `env` 查詢佢哋。使用 `resumeTuistPiSandbox({ sandboxId, cwd })` 喺 worker 重啟後重新連線到相同嘅檔案。喺舊連線上運行緊嘅指令唔會恢復。

當 worker 關閉時，請先關閉 harness。呼叫 `sandbox.close()` 以中斷連線，`sandbox.stop()` 以暫停 VM 並保留佢嘅磁碟，或者喺對話唔再需要時呼叫 `sandbox.destroy()` 將其刪除。
