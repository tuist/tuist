---
{
  "title": "外掛程式",
  "titleTemplate": ":title · 代理程式碼編寫 · 功能 · 指南 · Tuist",
  "description": "安裝 Tuist 的 Cursor 外掛程式，或安裝供應商中立的 Agent Plugins 套件。"
}
---

# 外掛程式

Tuist 將其代理技能與託管的 MCP 伺服器封裝為外掛程式，讓你可以一併安裝。請選擇符合你所用程式碼代理的套件。

## Claude Code

此 [Tuist Claude Code 市集](https://github.com/tuist/claude-plugin) 提供 Tuist 外掛程式，可透過以下方式安裝：

```bash
claude plugin marketplace add tuist/claude-plugin
claude plugin install tuist@tuist-plugins
```

此外掛程式提供 Tuist 技能，並將 Claude Code 連線至託管的 MCP 伺服器。

## Cursor

安裝 [Tuist 的 Cursor 外掛程式](https://github.com/tuist/cursor-plugin) 從 [Cursor 市集](https://cursor.com/marketplace):

1. 開啟 **自訂** ，位於 Cursor 側邊欄中。
2. 搜尋 **Tuist**.
3. 選取 **安裝**, ，然後選擇要為目前專案或你的使用者帳號安裝。

你也可以輸入 `/add-plugin` ，在 Cursor 中開啟相同的安裝流程。此外掛程式提供 Tuist 技能，並將 Cursor 連線至託管的 MCP 伺服器。

如果你的組織管理 Cursor 市集，請先匯入 `https://github.com/tuist/cursor-plugin` 從 **設定 → 外掛程式 → 團隊市集 → 匯入市集** 。

## 其他程式碼代理

此 [Tuist Agent Plugin](https://github.com/tuist/agent-plugin) 遵循開放且供應商中立的 [Agent Plugins](https://agent-plugins.org/) 標準。將相容的用戶端指向該儲存庫，並遵循該用戶端安裝或參照外掛程式目錄的指示：

```bash
git clone https://github.com/tuist/agent-plugin.git
```

它會安裝 Tuist 技能，並將 `https://tuist.dev/mcp` 註冊為遠端 MCP 伺服器。對於尚未支援 Agent Plugins 的用戶端，請安裝 <.localized_link href="/guides/features/agentic-coding/skills">技能</.localized_link> ，或另行設定 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 伺服器</.localized_link> 。

## 身分驗證

大多數技能會使用 Tuist 命令列介面，因此在要求代理存取你的專案資料前，請先完成一次驗證：

```bash
tuist auth login
```

託管的 MCP 伺服器會在必要時要求獨立登入。請參閱 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 指南</.localized_link> 以了解用戶端專屬的設定與驗證詳細資訊。
