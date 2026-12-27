---
{
  "title": "Orca",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist macOS 沙盒上运行 Orca 工作区，并将 Xcode 和 iOS 模拟器流式传输到 Orca。"
}
---
# Orca {#orca}

运行 [Orca](https://orca.dev) 工作区<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>。Orca 通过 SSH 连接到沙盒，并在其中运行终端、文件树和代理，因此代理可以使用 Xcode 进行构建，并在任何计算机上使用 iOS 模拟器。Orca 的模拟器面板会在你的桌面上显示沙盒的模拟器，你和你的代理都可以控制它。

每个工作区都有自己的沙盒。当你暂停工作区时，Orca 会暂停沙盒并保留其文件。恢复工作区会重新启动沙盒，而删除工作区则会删除沙盒。

## 前提条件 {#requirements}

- Orca 1.4.305 或更高版本，且需开启 **Cloud VM** 在“Settings → Experimental”中开启。
- 运行 Orca 的计算机上需安装 Node.js 22.19 或更高版本。
- 仓库需推送到具有 HTTPS 或 GitHub 远程地址的 Git 托管平台。沙盒会克隆该仓库并检出工作区起始的提交；你本地的检出及其未提交的更改不会被复制。
- 拥有沙盒权限的 Tuist 账号。使用 `tuist auth login` 登录，或将 `TUIST_TOKEN` 设置为具有 `account:sandboxes:write` 权限的<.localized_link href="/guides/server/authentication#account-tokens">账号令牌</.localized_link>。

## 添加 recipe {#setup}

将其添加到仓库根目录的 `orca.yaml` 中并提交，这样所有参与该仓库的人员都能获得该选项：

```yaml
environmentRecipes:
  - id: tuist-macos
    name: Tuist macOS sandbox
    create: npx --yes @tuist/orca-sandbox create
    suspend: npx --yes @tuist/orca-sandbox suspend
    resume: npx --yes @tuist/orca-sandbox resume
    destroy: npx --yes @tuist/orca-sandbox destroy
```

如果你属于多个 Tuist 账号，请在 `create` 命令中添加 `--account <handle>` 或设置 `TUIST_ACCOUNT_HANDLE`。若要选择 Xcode 版本或 macOS 版本，请在 `create` 中添加 `--xcode <version>` 或 `--os <macos-NN>`。Orca 的 `orca vm recipe doctor` 会警告这些命令不是仓库脚本，你可以忽略该警告。

## 创建工作区 {#workspace}

创建工作区并选择 **Tuist macOS 沙盒** 在 **Run on**. 首次运行时，Orca 会询问是否信任该仓库的 recipe。创建沙盒、克隆仓库并连接大约需要一分钟。

该 recipe 会执行以下操作：

- 创建一个 macOS 沙盒，并将仓库克隆到其中的 `~/work/<name>` 目录。
- 授权一个保存在你计算机 `~/.local/state/tuist-orca-sandbox` 目录下的 SSH 密钥。Orca 使用你的 Tuist 凭证通过 Tuist API 进行连接，因此沙盒无需公开地址。
- 对于 GitHub 仓库，克隆时仅将 GitHub 令牌传递给该次克隆操作。它会使用 `GH_TOKEN`, `GITHUB_TOKEN` 或 GitHub CLI 的令牌，并按此顺序使用，且绝不会将其发送至其他主机。只有当账户启用 **仅限创建者访问** （组织设置 → 沙盒）时，才会将令牌存储到沙盒的 github.com Git 凭据存储中，以便代理进行推送：否则，任何拥有该沙盒缓存访问权限的成员都可以在其中运行命令或创建快照，进而读取令牌。若未开启此功能，请在代理推送前自行在沙盒内登录 GitHub，理想情况下应使用仅限该仓库的令牌。
- 安装 [serve-sim](https://www.npmjs.com/package/serve-sim) 用于 Orca 的模拟器面板。

## 在沙盒中运行代理 {#agents}

代理在沙盒中运行，而不是在你的计算机上运行，因此每个代理都需要在其中安装并登录。在工作区中打开一个新标签页，并选择 **Install** 在 Claude 或 Codex 旁边，然后从代理终端登录。沙盒会存储代理的凭据以及 GitHub 令牌（如果已存储），直到你删除工作区。

## 使用 iOS 模拟器 {#simulator}

打开一个新标签页并选择手机图标以打开 Orca 的模拟器面板。选择一台设备，Orca 会在沙盒中启动它并将其流式传输到你的桌面。代理使用 `orca emulator` 命令（如 `orca emulator tap` 和 `orca emulator ax`）控制同一个模拟器，因此你可以观察它们的操作。

## 限制 {#limits}

- 仅支持 macOS 沙盒。Linux 沙盒不接受 Orca 所需的 SSH 连接。
- Tuist 会在一小时后断开每个 SSH 连接，此时 Orca 必须重新连接到工作区。
- 沙盒的生命周期为 24 小时，在工作区连接期间会续期。当生命周期耗尽时，Tuist 会暂停并归档沙盒，同时保留其文件。
