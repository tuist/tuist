---
{
  "title": "Pi",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Linux 或配备 Xcode 的 macOS 上的 Tuist 沙盒中运行 Pi 和 Pi Durable 编码工具。"
}
---
# Pi {#pi}

使用 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>作为 [Pi](https://github.com/earendil-works/pi) 或 [Pi Durable](https://github.com/earendil-works/pi/tree/main/packages/durable)。Pi 会将对话和模型凭证保留在你的机器或 worker 上。编码工具在沙盒中读取、编辑文件并运行命令。macOS 沙盒包含 Xcode，因此 Pi 可以在 Linux 主机上构建和测试 Apple 平台代码。

## 设置适配器 {#setup}

该适配器需要 Node.js 22.19 或更高版本。其身份验证方式与 Tuist CLI 相同：

- **通过 Pi 登录。** 在会话中运行 `/tuist-login`，或使用 `--tuist-login` 参数启动 Pi。Pi 会显示一个短代码，需在浏览器中批准。该会话与 Tuist CLI 的会话存储在一起，因此通过 Pi、`tuist auth login` 或 `mix tuist.login` 登录均可使它们全部登录，并且它们会刷新令牌而不会产生冲突。首次使用沙盒时，Pi 会询问你要使用哪个账户，并记住该对话中的选择。
- **使用账户令牌。** 对于 CI 或 Pi Durable worker，请创建一个具有 `account:sandboxes:write` 权限的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>，并将 `TUIST_TOKEN` 设置为该令牌，将 `TUIST_ACCOUNT_HANDLE` 设置为其所属账户。`TUIST_TOKEN` 的优先级高于已存储的会话。

该适配器不会将宿主机的环境变量或凭据传递给 Pi 的远程 shell。

## 在 Mac 沙盒上运行 Pi {#cli}

安装 Pi 1.9 并确保 npm 上提供 `@tuist/pi-sandbox` 0.1.0 或更高版本后，安装一次 Pi 包，然后启动沙盒会话：

```bash
pi install npm:@tuist/pi-sandbox
pi --tuist-login --tuist-sandbox macos
```

登录后请省略 `--tuist-login` 参数。让 Pi 运行 `xcodebuild -version`。其 `bash`, `read`, `write` 和 `edit` 工具，以及 `!` 和 `!!` shell 命令，均使用沙盒。对于 Linux，请使用 `--tuist-sandbox linux`，或者直接启动 `pi` 并使用 `/tuist-sandbox` 在运行时选择沙盒。当模型从沙盒中读取 PNG、JPEG、GIF 或 WebP 文件（例如模拟器截图）时，Pi 会将其作为图像传递给模型，并在支持图像的终端中内联显示。

其他扩展和 MCP 工具仍可以在主机上运行。要仅加载此扩展并禁用 MCP，请运行：

```bash
pi --no-extensions --no-mcp -e npm:@tuist/pi-sandbox \
  --tuist-sandbox macos
```

## 切换或恢复沙盒 {#switch}

运行 `/tuist-sandbox` 以创建新的 Mac 或 Linux 沙盒，重新连接到已记住的沙盒，或者附加到来自你的账户或通过 ID 指定的最近使用的沙盒。Pi 会将沙盒 ID 和工作目录与对话一起保存。当你重新打开对话时，Pi 会在第一次工具调用时重新连接。如果沙盒不再可用，请使用 `/tuist-sandbox` 选择另一个。

当你切换或退出时，扩展会暂停它创建的沙盒，保留其文件。它只会从你附加的沙盒断开连接。你还可以在启动 Pi 之前设置 `TUIST_SANDBOX_ID` 和 `TUIST_SANDBOX_CWD`。你的本地检出不会被挂载；请使用已检出你的仓库的沙盒，或者让 Pi 在那里克隆它。

## 在沙盒中运行 Pi Durable 工具 {#durable}

一旦 0.1.0 可用，在你的 Pi Durable 应用中运行 `npm install @tuist/pi-sandbox`。要从源代码尝试，请在适配器目录中运行 `npm pack` 并改为安装 tarball。将沙盒的 `env` 以及你的模型目录和 Durable 存储传递给 `Harness.open`：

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

该示例在 harness 的所有对话中共享沙盒。要为每个对话提供自己的沙盒，请将沙盒 ID 和工作目录与该对话一起保存，并让 `env` 查找它们。在 worker 重启后，使用 `resumeTuistPiSandbox({ sandboxId, cwd })` 重新连接到相同的文件。在旧连接上运行的命令不会恢复。

当 worker 关闭时，请先关闭 harness。调用 `sandbox.close()` 以断开连接，调用 `sandbox.stop()` 以暂停 VM 并保留其磁盘，或者在对话不再需要它时调用 `sandbox.destroy()` 将其删除。
