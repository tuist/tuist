---
{
  "title": "Pi",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Linux 或搭載 Xcode 的 macOS 上，於 Tuist 沙盒中執行 Pi 與 Pi Durable 程式碼工具。"
}
---
# Pi {#pi}

使用 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 作為 [Pi](https://github.com/earendil-works/pi) 或 [Pi Durable](https://github.com/earendil-works/pi/tree/main/packages/durable). Pi 會將對話與模型憑證保留在你的機器或 worker 上。程式碼工具會在沙盒中讀取、編輯檔案並執行指令。macOS 沙盒包含 Xcode，因此 Pi 可以從 Linux 主機建置並測試 Apple 平台程式碼。

## 設定配接器 {#setup}

此配接器需要 Node.js 22.19 或更高版本。其驗證方式與 Tuist CLI 相同：

- **從 Pi 登入。** 在工作階段中執行 `/tuist-login`，或以 `--tuist-login` 啟動 Pi。Pi 會顯示一組短代碼以供在瀏覽器中核准。該工作階段與 Tuist CLI 的工作階段儲存在一處，因此透過 Pi、`tuist auth login` 或 `mix tuist.login` 登入，即可讓它們全部登入，且它們會在不衝突的情況下重新整理。首次使用沙箱時，Pi 會詢問要使用哪個帳戶，並記住該對話的選擇。
- **使用帳戶權杖。** 對於 CI 或 Pi Durable worker，請建立具有 `account:sandboxes:write` 範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>，並將 `TUIST_TOKEN` 設定為該權杖，將 `TUIST_ACCOUNT_HANDLE` 設定為其帳戶。`TUIST_TOKEN` 的優先順序高於儲存的工作階段。

此配接器不會將主機的環境變數或憑證傳遞至 Pi 的遠端 shell。

## 在 Mac 沙盒上執行 Pi {#cli}

安裝 Pi 1.9 且 npm 上提供 `@tuist/pi-sandbox` 0.1.0 或更新版本後，安裝一次 Pi 套件，然後啟動沙盒工作階段：

```bash
pi install npm:@tuist/pi-sandbox
pi --tuist-login --tuist-sandbox macos
```

登入後請省略 `--tuist-login`。要求 Pi 執行 `xcodebuild -version`。其 `bash`, `read`, `write` 和 `edit` 工具，以及 `!` 和 `!!` shell 指令，會使用沙箱。對於 Linux 請使用 `--tuist-sandbox linux`，或啟動一般的 `pi` 並使用 `/tuist-sandbox` 在執行階段選擇沙箱。當模型從沙箱讀取 PNG、JPEG、GIF 或 WebP 檔案（例如模擬器截圖）時，Pi 會將其作為圖片傳遞給模型，並在支援圖片的終端機中內嵌顯示。

其他擴充功能與 MCP 工具仍可在主機上執行。若僅載入此擴充功能並停用 MCP，請執行：

```bash
pi --no-extensions --no-mcp -e npm:@tuist/pi-sandbox \
  --tuist-sandbox macos
```

## 切換或恢復沙盒 {#switch}

執行 `/tuist-sandbox` 以建立新的 Mac 或 Linux 沙盒、重新連線到已記住的沙盒，或附加到帳戶中最近的沙盒或透過 ID 附加。Pi 會將沙盒 ID 與工作目錄與對話一起儲存。當你重新開啟對話時，Pi 會在第一次工具呼叫時重新連線。如果沙盒不再可用，請使用 `/tuist-sandbox` 選擇另一個。

當你切換或結束時，此擴充功能會暫停其建立的沙盒，保留其檔案。它僅中斷與你附加的沙盒的連線。你也可以在啟動 Pi 前設定 `TUIST_SANDBOX_ID` 和 `TUIST_SANDBOX_CWD`。你的本機 checkout 不會被掛載；請使用已 checkout 儲存庫的沙盒，或讓 Pi 將其複製到該處。

## 在沙盒中執行 Pi Durable 工具 {#durable}

在 0.1.0 可用後，於你的 Pi Durable 應用程式中執行 `npm install @tuist/pi-sandbox`。若要從原始碼嘗試，請在配接器目錄中執行 `npm pack` 並改為安裝該 tarball。將沙盒的 `env` 連同你的模型目錄與 Durable 儲存空間傳遞給 `Harness.open`：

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

此範例在 harness 中的所有對話之間共用沙盒。若要為每個對話提供專屬的沙盒，請將沙盒 ID 與工作目錄與該對話一起儲存，並讓 `env` 查詢它們。在 worker 重新啟動後，使用 `resumeTuistPiSandbox({ sandboxId, cwd })` 重新連線到相同的檔案。在舊連線上執行的指令不會恢復。

當 worker 關閉時，請先關閉 harness。呼叫 `sandbox.close()` 以中斷連線，`sandbox.stop()` 以暫停 VM 並保留其磁碟，或 `sandbox.destroy()` 以在對話不再需要時將其刪除。
