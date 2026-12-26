---
{
  "title": "Pi Roam",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "将 Tuist Mac 和 Linux 沙盒添加到 Pi Roam，使其会话能够使用 Xcode 构建和测试应用。"
}
---
# Pi Roam {#pi-roam}

将 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>作为机器添加到 Pi Roam，并在任意会话中使用它：在配备 Xcode 的 Mac 上，或在 Linux 上。Pi 会在其中编辑文件并运行命令，你可以在对话旁边打开同一台机器的文件和终端。

## 前提条件 {#requirements}

- Pi Roam 1.11 或更高版本，运行在你拥有的 Pi 上。只有所有者可以安装插件和添加沙盒。
- 一个 Tuist 账号。

## 安装插件 {#install}

1. 在 Pi Roam 中，打开 **设置 → 插件** 并点击 **添加插件**.
2. 输入 `npm:@tuist/pi-sandbox` 并点击 **查找**.
3. 点击 **安装**.

## 添加沙盒 {#add}

1. 在 **设置**, 点击 **初次使用**, 然后 **机器**, 并选择 **Tuist 沙盒**.
2. 点击 **使用 Tuist 登录**. Tuist 将在新标签页中打开。检查其显示的代码是否与 Pi Roam 相同，并予以批准。
3. 返回 Pi Roam，选择 macOS 或 Linux 以及要使用的 Tuist 账号。在 macOS 上，你还可以输入 Xcode 版本。
4. 点击 **创建**. Linux 沙盒需要几秒钟，Mac 沙盒最多需要一分钟。

你只需登录一次。下次添加沙盒时直接从第 3 步开始。

## 在沙盒中工作 {#work}

打开会话并发送第一条消息。然后点击消息输入框下方出现的电脑图标，并选择 **Tuist 沙盒** 和一个文件夹。让 Pi 运行 `xcodebuild -version`，或在 Linux 上运行 `uname -a`。

沙盒启动时不包含你的代码，因此请先让 Pi 克隆你的仓库。若要自己运行命令，请点击 **+** 在会话顶部，并选择 **终端**.

## 暂停和删除 {#pausing}

沙盒在最后一次使用约两小时后会自动暂停。其中的文件会保留，但正在运行的命令会停止。暂停期间免费，你或 Pi 下次使用时即可恢复。保持打开的标签页或终端不会让沙盒持续运行，但打开其任一会话即可将其恢复。

要删除沙盒及其文件，请在 **设置** 并点击 **删除**.
