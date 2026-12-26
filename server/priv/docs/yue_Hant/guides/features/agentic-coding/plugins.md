---
{
  "title": "插件",
  "titleTemplate": ":title · 代理程式編程 · 功能 · 指南 · Tuist",
  "description": "安裝 Tuist 嘅 Cursor 插件，或供應商中立嘅 Agent Plugins 套件。"
}
---

# 插件

Tuist 將佢嘅代理技能同託管 MCP 伺服器打包成插件，等你可以一齊安裝。請選擇配合你編程代理嘅套件。

## Claude Code

「 [Tuist Claude Code 市場」](https://github.com/tuist/claude-plugin) 提供 Tuist 插件安裝於：

```bash
claude plugin marketplace add tuist/claude-plugin
claude plugin install tuist@tuist-plugins
```

呢個插件提供 Tuist 技能，並將 Claude Code 連接至託管 MCP 伺服器。

## Cursor

安裝 [Tuist Cursor 插件](https://github.com/tuist/cursor-plugin) 自 [Cursor 市場](https://cursor.com/marketplace):

1. 開啟 **「自訂」** 喺 Cursor 側邊欄。
2. 搜尋 **Tuist**.
3. 選取 **安裝**, 然後選擇係為目前專案定係你嘅用戶帳戶安裝。

你亦可以輸入 `/add-plugin` 喺 Cursor 入面開啟同樣嘅安裝流程。呢個插件提供 Tuist 技能，並將 Cursor 連接至託管 MCP 伺服器。

如果你嘅機構管理 Cursor 市場，請匯入 `https://github.com/tuist/cursor-plugin` 自 **設定 → 插件 → 團隊市場 → 匯入市場** 先。

## 其他編程代理

「 [Tuist Agent Plugin」](https://github.com/tuist/agent-plugin) 遵循開放、供應商中立嘅 [Agent Plugins](https://agent-plugins.org/) 標準。將兼容嘅客戶端指向儲存庫，並遵循該客戶端安裝或參考插件目錄嘅指示：

```bash
git clone https://github.com/tuist/agent-plugin.git
```

佢會安裝 Tuist 技能並註冊 `https://tuist.dev/mcp` 為遠端 MCP 伺服器。對於尚未支援 Agent Plugins 嘅客戶端，請安裝 <.localized_link href="/guides/features/agentic-coding/skills">技能</.localized_link> 或設定 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 伺服器</.localized_link> 分別進行。

## 驗證

大部分技能都會使用 Tuist 命令列介面，所以喺要求 agent 存取你嘅專案資料之前，請先完成一次驗證：

```bash
tuist auth login
```

託管嘅 MCP 伺服器會喺需要時要求獨立登入。請參閱 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 指南</.localized_link> 以了解特定用戶端嘅設定同驗證詳情。
