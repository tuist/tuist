---
{
  "title": "e2e",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist Mac 沙盒的远程 iOS 模拟器上，从 Linux 或 macOS 运行 e2e 测试和代理驱动的 iOS 检查。"
}
---
# e2e {#e2e}

运行 [e2e](https://e2e.com/docs) 从 Linux 或 macOS 工作站或 CI 运行器运行，同时你的 iOS 应用运行在 Tuist <.localized_link href="/guides/features/sandboxes">Mac 沙盒</.localized_link>的模拟器上。将同一目标用于自动化测试，以及需要通过 e2e 的 MCP 服务器检查、点击或捕获应用的代理。

## 安装与身份验证 {#install}

你需要 Node.js 22.x 系列的 22.22.3 或更高版本，或 Node.js 24.8 或更高版本，并确保 `PATH` 中包含 Tuist CLI 以及 `tuist sandbox port-forward` 命令.

```bash
npm install -D @tuist/e2e@^0.1.0 @e2e-dev/mobile@^0.13.1 e2e@^0.26.1

tuist auth login
export TUIST_ACCOUNT_HANDLE=my-account
```

在 CI 中，使用存储的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>设置 `TUIST_TOKEN`，并赋予 `account:sandboxes:write` 权限，而不是进行交互式登录。

## 在 iOS 上运行测试 {#test}

创建 `e2e.config.ts`，配置一个打开模拟器设置应用的 iOS 目标：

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

将此冒烟测试保存为 `tests/settings.e2e.ts`:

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

要测试你自己的应用，请将 `app` 替换为 `{ appPath: "./artifacts/MyApp.app" }`。首先为 Apple 芯片 iOS 模拟器构建应用。适配器会安装 `.app` 包；它不会编译应用，也不会安装为物理设备构建的 `.ipa`。

## 让代理访问模拟器 {#mcp}

在你的代理中将 `npx e2e mcp --target ios` 注册为 stdio MCP 服务器，并将其工作目录设置为包含 `e2e.config.ts` 的文件夹。让代理打开一个 `ios` 会话，观察应用，点击可见控件并截图。完成后关闭会话。

## 模拟器与沙盒生命周期 {#lifecycle}

适配器默认使用 Xcode 26.6、iOS 26.5 和 iPhone 17 Pro。要更改这些设置，请将 `xcode`, `runtime` 和 `device` 传递给 `tuistSimulators()`，并指定兼容的 Xcode 版本以及 CoreSimulator 运行时和设备类型标识符。

每个 worker 或 MCP 会话都会分配一个计费的 Mac 沙盒，并通过身份验证隧道进行连接。适配器会在拆卸时删除沙盒。如果客户端在清理前退出，沙盒的运行时间限制为 30 分钟。该适配器仅支持 iOS 模拟器。
