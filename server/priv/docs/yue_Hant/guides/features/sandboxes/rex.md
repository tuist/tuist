---
{
  "title": "Rex",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺你嘅編程代理旁邊嘅 Rex 面板入面，開啟 Tuist Mac 同 Linux 沙盒，以及即時 iOS 模擬器。"
}
---
# Rex {#rex}

喺 <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 面板入面開啟 Tuist [Rex](https://www.superlogical.com/rex) 終端機入面，你嘅編程代理旁邊：一個配備 Xcode 嘅 Mac shell、一個 Linux shell，或者一個可以點擊同輸入嘅即時 iOS 模擬器。

## 安裝 {#install}

你需要 Rex、Node.js 22.19 或之後版本，以及用 `tuist auth login` 登入嘅 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>。然後執行：

```bash
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

安裝程式會加入 `@tuist/rex` 套件、喺你嘅 Rex `init.lua` 加一行設定，仲有一個教識你嘅代理使用佢嘅技能。

## 開啟面板 {#open}

按下 <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>，然後按 <.shortcut_key size="small">O</.shortcut_key>，再選擇 Mac、Linux 機器或模擬器。<.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>然後按 <.shortcut_key size="small">M</.shortcut_key>, <.shortcut_key size="small">L</.shortcut_key> 或 <.shortcut_key size="small">S</.shortcut_key> 可以直接開啟。

喺模擬器面板，點擊即係觸碰，拖動即係滑動，撳 <.shortcut_key size="small">I</.shortcut_key> 輸入（<.shortcut_key size="small">Esc</.shortcut_key> 停止），<.shortcut_key size="small">H</.shortcut_key> 返回主畫面，<.shortcut_key size="small">Q</.shortcut_key> 關閉。畫面每秒大約重新繪畫四次。

你嘅代理可以用 `tuist-rex open mac` 同 `tuist-rex open sim` 開啟同樣嘅面板.

## 暫停 {#pausing}

當你關閉最後一個使用沙盒嘅面板時，外掛程式會暫停佢並保留佢嘅檔案。下一個面板會恢復佢。執行 `tuist-rex pause` 可以即刻暫停所有沙盒，或者執行 `tuist-rex delete <id>` 刪除其中一個。
