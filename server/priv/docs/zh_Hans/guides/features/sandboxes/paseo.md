---
{
  "title": "Paseo",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Paseo 中打开 Linux 和 macOS 工作区，运行 Codex 并在 Tuist 沙盒中与 iOS 模拟器交互。"
}
---
# Paseo {#paseo}

Tuist 插件将远程工作区添加到 [Paseo](https://paseo.sh). 选择 Linux 可获得 shell、Git 和 Codex，或选择 macOS 以使用 Xcode 构建和测试 Apple 应用。每个<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>在 Paseo 中显示为已连接的主机。

## 连接 Tuist 账户 {#connect}

在运行 Paseo 守护进程的机器上使用 Paseo 0.23 或更高版本、Node.js 24 和 npm。使用 Tuist CLI 登录，并将 `TUIST_ACCOUNT_HANDLE` 设置为负责支付计算费用的账户。例如，启动独立守护进程：

```bash
tuist auth login
TUIST_ACCOUNT_HANDLE=your-account paseo daemon run
```

如果守护进程已作为服务运行，请在其环境中设置 `TUIST_ACCOUNT_HANDLE` 并重启。除了使用 CLI 会话，你还可以为守护进程提供一个具有 `account:sandboxes:write` 权限的 `TUIST_TOKEN`。请仅使用受信任的守护进程。能够管理该守护进程的人也可以操作你的沙盒。

## 安装插件 {#install}

在以下位置启用插件 **设置 → 插件**. 在守护进程机器的第二个终端中，运行：

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

在 Paseo 中允许该插件。打开 **Tuist 沙盒** 在侧边栏中，然后选择 **创建** 在 Linux 或 macOS 旁。该插件会在沙盒中通过 npm 安装 Paseo 和 Codex，并通过 Paseo 的加密中继进行连接。两台机器都需要能够出站访问该中继。

## 启动会话 {#session}

当沙盒显示 **在线**, 时，选择 **打开工作区**. 工作区初始为空。在其终端中，克隆你的仓库并登录 Codex：

```bash
git clone https://github.com/your-org/your-repo.git .
codex login --device-auth
```

在 Paseo 中开始对话，并让 Codex 运行你的测试。文件、代理历史记录和提供商凭据都保存在沙盒中。该插件不会复制你的本地检出内容，也不会转发你的本地模型凭据。

## 使用 iOS 模拟器 {#simulator}

选择 **模拟器** 在 macOS 行。该插件会复用正在运行的 iPhone 或启动一个新的，然后从 npm 启动 `serve-sim`。从工作区在该设备上运行你的应用。你可以在 Paseo 的桌面浏览器面板或外部浏览器的预览中进行点击和输入。请保持预览 URL 私密，因为它包含访问凭据。

## 停止计算资源计费 {#pause}

每个 Paseo 守护进程的每个账户可以保留一个 Linux 沙盒和一个 macOS 沙盒。会话最长运行六小时，即使你关闭 Paseo 也是如此。关闭所有模拟器预览并选择 **暂停** 以停止计算资源计费。 **恢复** 会保留你的文件，但在归档后你可能需要重启进程。

选择 **删除** 以永久移除沙盒及其文件和代理历史记录。卸载插件会保留你在 Tuist 中的沙盒。
