---
{
  "title": "Rex",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在你的 AI 程式設計代理旁的 Rex 窗格中，開啟 Tuist Mac 與 Linux 沙盒以及即時的 iOS 模擬器。"
}
---
# Rex {#rex}

在 <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 的窗格中開啟 Tuist [Rex](https://www.superlogical.com/rex) 終端機中，緊鄰你的 AI 程式設計代理：配備 Xcode 的 Mac 終端機、Linux 終端機，或是可以點擊與輸入的即時 iOS 模擬器。

## 安裝 {#install}

你需要 Rex、Node.js 22.19 或更新版本，以及使用 `tuist auth login` 登入的 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>。接著執行：

```bash
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

安裝程式會新增 `@tuist/rex` 套件、在 Rex `init.lua` 中加入一行設定，並新增一項技能來教導你的代理如何使用它。

## 開啟窗格 {#open}

按下 <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>，然後按下 <.shortcut_key size="small">O</.shortcut_key>，並選擇 Mac、Linux 機器或模擬器。<.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key> 然後按下 <.shortcut_key size="small">M</.shortcut_key>, <.shortcut_key size="small">L</.shortcut_key> 或 <.shortcut_key size="small">S</.shortcut_key> 可直接開啟。

在模擬器面板中，點擊即為輕觸，拖曳即為滑動，按下 <.shortcut_key size="small">I</.shortcut_key> 進行輸入（按 <.shortcut_key size="small">Esc</.shortcut_key> 停止），按 <.shortcut_key size="small">H</.shortcut_key> 返回主畫面，按 <.shortcut_key size="small">Q</.shortcut_key> 關閉。畫面約每秒重新繪製四次。

你的代理可以使用 `tuist-rex open mac` 和 `tuist-rex open sim` 開啟相同的窗格.

## 暫停 {#pausing}

當你關閉最後一個使用沙盒的窗格時，外掛會將其暫停並保留其檔案。下一個窗格會將其恢復執行。執行 `tuist-rex pause` 可立即暫停所有沙盒，或執行 `tuist-rex delete <id>` 來刪除其中一個。
