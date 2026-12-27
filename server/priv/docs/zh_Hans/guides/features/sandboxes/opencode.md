---
{
  "title": "OpenCode",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Linux 或带 Xcode 的 macOS 上的 Tuist 沙盒中运行 OpenCode 的编码工具。"
}
---
# OpenCode {#opencode}

使用 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 作为 [OpenCode](https://opencode.ai)。OpenCode 将其界面、对话和模型凭证保留在你的机器上。其编码工具在沙盒中读取、编辑和搜索文件并运行命令，支持 Linux 或 macOS。大多数项目请使用 Linux 沙盒，而 macOS 沙盒包含 Xcode 和模拟器，可用于从任何机器构建、测试和运行 Apple 平台应用。

## 安装插件 {#install}

该插件适用于 OpenCode 1.18.29 及更高版本和 OpenCode 2。将 `@tuist/opencode-sandbox` 添加到全局 `~/.config/opencode/opencode.json` 中的 plugins，或添加到项目的 `opencode.json` 中以仅在该项目中使用沙盒。

在 OpenCode 2 中：

```json
{
  "plugins": [{ "package": "@tuist/opencode-sandbox" }]
}
```

在 OpenCode 1 中：

```json
{
  "plugin": ["@tuist/opencode-sandbox"]
}
```

启动 OpenCode 并要求其运行 `uname -a`。首次工具调用会创建一个 Linux 沙盒，这需要几秒钟。

要默认使用 macOS 沙盒，请设置 `platform` 选项。启动它们最多需要一分钟。

```json
{
  "plugins": [
    { "package": "@tuist/opencode-sandbox", "options": { "platform": "macos" } }
  ]
}
```

在 OpenCode 1 中，条目为 `["@tuist/opencode-sandbox", { "platform": "macos" }]`。无论哪种方式，`/tuist-sandbox macos` 或 `/tuist-sandbox linux` 均可切换单个会话。

## 登录 {#sign-in}

该插件的认证方式与 Tuist CLI 相同：

- **从 OpenCode 登录。** 如果你运行过 `tuist auth login`，OpenCode 将使用该会话并刷新它，且不会与 CLI 冲突。否则，首次工具调用会打开浏览器进行登录。OpenCode 2 会在会话中显示登录提示，包含链接和需要核对的代码，关闭提示则取消登录。OpenCode 1 会在通知和工具标题中显示代码。在 OpenCode 2 中，可以使用 `/tuist-login` 提前登录。该会话与 Tuist CLI 共享，因此只需登录一次即可同时用于两者。
- **使用账户令牌。** 对于 CI，请创建一个具有 `account:sandboxes:write` 作用域的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>，并将 `TUIST_TOKEN` 设置为该令牌，将 `TUIST_ACCOUNT_HANDLE` 设置为其所属账户。`TUIST_TOKEN` 的优先级高于已存储的会话。

如果你属于多个组织，OpenCode 2 会询问哪个账户拥有该会话的沙盒。在 OpenCode 1 中，或者要跳过此问题，请设置 `account` 选项或 `TUIST_ACCOUNT_HANDLE`.

## 沙盒中运行的内容 {#tools}

该插件将 OpenCode 的内置工具替换为使用沙盒的版本：`read`, `write`, `edit`, `glob`, `grep` 和所有环境下的 shell，以及 OpenCode 2 中的 `patch` 和 `apply_patch`, `multiedit` 和 OpenCode 1 中的 `list`。子代理使用其父会话的沙盒。OpenCode 本身、网络请求、技能和 MCP 服务器仍在你的机器上运行。

你的本地签出不会被挂载。使用 `repository` 选项可以启动一个 macOS 沙盒并签出关联的 GitHub 仓库，或者让 OpenCode 在沙盒中克隆它。

## 切换或恢复沙盒 {#switch}

每个 OpenCode 会话都保留自己的沙盒。当你稍后继续某个会话时，插件会重新连接到同一个沙盒，如果它被暂停则恢复它。如果 15 分钟内没有工具调用或 OpenCode 退出，插件会暂停它创建的沙盒，从而保留其文件。

运行 `/tuist-sandbox` 来选择会话的沙盒。在 OpenCode 2 中，它会打开一个选择器，包含当前沙盒、新的 macOS 或 Linux 沙盒、你账户最近的沙盒，以及用于输入任意沙盒 ID 的字段。在 OpenCode 1 中，代理会列出相同的选项并询问你要使用哪一个。你也可以使用 `/tuist-sandbox macos` 跳过选择器, `/tuist-sandbox linux` 或 `/tuist-sandbox <id>`。该插件仅从你附加的沙盒断开连接，且永远不会暂停它们。

## 模拟器 {#simulators}

在 macOS 沙盒中，代理使用 `sim_boot` 驱动 iOS、iPadOS、tvOS、watchOS 和 visionOS 模拟器, `sim_screenshot`, `sim_describe`（辅助功能树）、`sim_tap`, `sim_swipe`, `sim_type`, `sim_button` 和 `sim_launch`. `sim_boot` 接受设备名称，例如 `Apple TV 4K (3rd generation)` 或 `Apple Vision Pro`，并在其平台的最新运行时上启动它。如果没有指定，它将启动最新的 Pro iPhone。截图会以图像形式传递给模型。模拟器工具需要 macOS 沙盒；在 Linux 沙盒中，它们会要求你切换。

OpenCode 的终端界面无法绘制模拟器，因此 `sim_boot` 会返回一个链接，在浏览器中实时显示模拟器，你也可以在其中点击和输入。该链接指向你机器上的一个端口，Tuist API 会将其转发到沙盒，并在 OpenCode 运行期间有效。运行 `/tuist-sim` 以启动模拟器并获取其链接。将 `simulatorView` 选项设置为 `false` 可关闭该链接。

## 选项 {#options}

| 选项 | 环境变量 | 用途 |
| --- | --- | --- |
| `platform` | `TUIST_SANDBOX_PLATFORM` | `macos` 或 `linux` 用于新沙盒。默认为 Linux。 |
| `account` | `TUIST_ACCOUNT_HANDLE` | 拥有这些沙盒的 Tuist 账户。 |
| `xcodeVersion` | `TUIST_SANDBOX_XCODE_VERSION` | macOS 沙盒的确切 Xcode 版本，例如 `26.1.1`. |
| `repository` | | 已连接的 GitHub 仓库，例如 `acme/app`，在 macOS 沙盒中签出至 `~/work/app`。 |
| `sandboxId` | `TUIST_SANDBOX_ID` | 将新会话附加到此沙盒，而非创建新沙盒。 |
| `cwd` | `TUIST_SANDBOX_CWD` | 沙盒中的工作目录。 |
| `idleMinutes` | | 沙盒在无工具调用后暂停的等待分钟数。默认为 15；设为 `0` 则保持运行。 |
| `simulatorView` | | `sim_boot` 是否返回实时视图链接。默认为 `true`. |

环境变量优先于选项。
