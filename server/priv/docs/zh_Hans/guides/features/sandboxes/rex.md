---
{
  "title": "Rex",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在编码智能体旁的 Rex 窗格中打开 Tuist Mac 和 Linux 沙盒以及实时 iOS 模拟器。"
}
---
# Rex {#rex}

在 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 的窗格中打开 [Rex](https://www.superlogical.com/rex) 终端中，位于你的编码智能体旁边：一个带有 Xcode 的 Mac shell、一个 Linux shell，或一个可以点击和输入的实时 iOS 模拟器。

## 安装 {#install}

你需要 Rex、Node.js 22.19 或更高版本，以及使用 `tuist auth login` 登录的 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>。然后运行：

```bash
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

安装程序会添加 `@tuist/rex` 包、在 Rex `init.lua` 中添加一行代码，并添加一项教你的智能体如何使用它的技能。

## 打开窗格 {#open}

按下 <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>，然后按 <.shortcut_key size="small">O</.shortcut_key>，并选择 Mac、Linux 机器或模拟器。<.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>，然后按 <.shortcut_key size="small">M</.shortcut_key>, <.shortcut_key size="small">L</.shortcut_key> 或 <.shortcut_key size="small">S</.shortcut_key> 可直接打开一个。

在模拟器面板中，点击即轻触，拖动即滑动，按 <.shortcut_key size="small">I</.shortcut_key> 输入（按 <.shortcut_key size="small">Esc</.shortcut_key> 停止），按 <.shortcut_key size="small">H</.shortcut_key> 回到主屏幕，按 <.shortcut_key size="small">Q</.shortcut_key> 关闭。画面每秒大约刷新四次。

你的智能体可以使用 `tuist-rex open mac` 和 `tuist-rex open sim` 打开相同的窗格.

## 暂停 {#pausing}

当你关闭使用沙盒的最后一个窗格时，插件会暂停它并保留其文件。下一个窗格会恢复它。运行 `tuist-rex pause` 可立即暂停所有沙盒，或运行 `tuist-rex delete <id>` 删除其中一个。
