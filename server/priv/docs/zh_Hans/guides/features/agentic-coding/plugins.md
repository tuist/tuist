---
{
  "title": "插件",
  "titleTemplate": ":title · 智能体编程 · 功能 · 指南 · Tuist",
  "description": "安装适用于 Cursor 的 Tuist 插件或中立的 Agent Plugins 包。"
}
---

# 插件

Tuist 将其智能体技能和托管 MCP 服务器打包为插件，以便你可以同时安装两者。请选择与你的编程智能体相匹配的包。

## Claude Code

该 [Tuist Claude Code 市场](https://github.com/tuist/claude-plugin) 提供 Tuist 插件，可通过以下方式安装：

```bash
claude plugin marketplace add tuist/claude-plugin
claude plugin install tuist@tuist-plugins
```

该插件提供 Tuist 技能，并将 Claude Code 连接到托管 MCP 服务器。

## Cursor

安装  [适用于 Cursor 的 Tuist 插件](https://github.com/tuist/cursor-plugin) ，从  [Cursor 市场](https://cursor.com/marketplace):

1. 打开 **自定义** ，位于 Cursor 侧边栏。
2. 搜索 **Tuist**.
3. 选择 **安装**, ，然后选择是为当前项目还是你的用户账户安装。

你也可以输入 `/add-plugin` 在 Cursor 中以打开相同的安装流程。该插件提供 Tuist 技能，并将 Cursor 连接到托管 MCP 服务器。

如果你的组织管理 Cursor 市场，请先导入 `https://github.com/tuist/cursor-plugin` ，从  **设置 → 插件 → 团队市场 → 导入市场** 。

## 其他编程智能体

该 [Tuist Agent Plugin](https://github.com/tuist/agent-plugin) 遵循开放、中立的 [Agent Plugins](https://agent-plugins.org/) 标准。将兼容的客户端指向该仓库，并按照该客户端的说明安装或引用插件目录：

```bash
git clone https://github.com/tuist/agent-plugin.git
```

它会安装 Tuist 技能并注册 `https://tuist.dev/mcp` 为远程 MCP 服务器。对于尚不支持 Agent Plugins 的客户端，请安装 <.localized_link href="/guides/features/agentic-coding/skills">技能</.localized_link> 或单独配置 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 服务器</.localized_link> 。

## 身份验证

大多数技能使用 Tuist 命令行界面，因此在让智能体访问你的项目数据前，请先完成一次身份验证：

```bash
tuist auth login
```

托管的 MCP 服务器会在需要时要求单独登录。请参阅 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 指南</.localized_link> 了解特定客户端的设置和身份验证详情。
