---
{
  "title": "Paseo",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Paseo 中打开 Linux 和 macOS 工作区，运行编码代理并在实时模拟器中试用你的应用。"
}
---
# Paseo {#paseo}

Tuist 插件将远程工作区添加到 [Paseo](https://paseo.sh). 选择 Linux 可获得 shell、Git 和 Codex，或选择 macOS 以使用 Xcode 构建和测试 Apple 应用。每个<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>在 Paseo 中显示为已连接的主机。

## 连接 Tuist 账户 {#connect}

使用 Paseo 0.23 或更高版本、Node.js 24 和 npm。在运行 Paseo 守护进程的机器上，使用 `tuist auth login` 登录。请仅使用受信任的守护进程。能够管理该守护进程的人也可以操作你的沙盒。

## 安装插件 {#install}

在以下位置启用插件 **设置 → 插件**. 在守护进程机器上，运行：

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

在 Paseo 中允许该插件并打开 **Tuist 沙盒** 在侧边栏中。在 **计费组织**, 中选择你的个人账户或组织。如果只有一个选项，Paseo 会自动选择。Paseo 会记住你在此设备上的选择。

选择 **创建** 在 Linux 或 macOS 旁。该插件会在沙盒中通过 npm 安装 Paseo 和 Codex，并通过 Paseo 的加密中继进行连接。两台机器都需要能够出站访问该中继。

![Paseo 显示 Linux 和 macOS 在线，侧边栏中为每个主机显示一个工作区](/marketing/images/changelog/2026.12.29-paseo.webp)

## 启动会话 {#session}

当沙盒显示 **在线**, 选择文件夹图标 (**打开工作区**). 终端和代理在沙盒中运行。每个新工作区初始为空，不包含你的本地代码检出或凭据。你的文件和代理历史记录会在各会话间保留。

## 模拟器 {#simulator}

选择手机图标 (**模拟器**) 在 macOS 旁边。Paseo 会打开正在运行的模拟器的实时预览，或为你启动一个。让你的代理在该设备上构建并运行你的应用。

![实时 iPhone 预览，设备列表中选中了串流设备](/marketing/images/changelog/2026.12.29-paseo-simulator.webp)

你可以在 Paseo 的桌面浏览器面板或外部浏览器中点击预览并进行输入。请保持预览 URL 私密，因为它包含访问凭据。

## 停止计算资源计费 {#pause}

每个 Paseo 守护进程的每个账户可以保留一个 Linux 沙盒和一个 macOS 沙盒。会话最长运行六小时，即使你关闭 Paseo 也是如此。关闭所有模拟器预览并选择 **暂停** 以停止计算资源计费。 **恢复** 会保留你的文件，但在归档后你可能需要重启进程。

选择 **删除** 以永久移除沙盒及其文件和代理历史记录。卸载插件会保留你在 Tuist 中的沙盒。
