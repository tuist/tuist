---
{
  "title": "技能",
  "titleTemplate": ":title · 智能体编码 · 功能 · 指南 · Tuist",
  "description": "预构建的技能，供编码智能体执行项目迁移等常见 Tuist 任务。"
}
---

# 技能

技能是用于执行复杂、多步骤 Tuist 任务的预构建指令集。无需手动引导智能体完成迁移或设置流程，只需安装技能并让智能体自行处理即可。

如果你的编码智能体支持插件， <.localized_link href="/guides/features/agentic-coding/plugins">Tuist 插件</.localized_link> 可一并安装这些技能与托管的模型上下文协议服务器。

## 可用技能

| 技能 | 描述 |
| --- | --- |
| `migrate` | 将现有 Xcode 项目迁移到 Tuist 生成的工作区，包含构建和运行验证、外部依赖映射以及迁移检查清单。 |
| `generated-projects` | 指导在 Tuist 生成的工作区中的日常工作：生成、构建/测试命令以及可构建文件夹。 |
| `fix-flaky-tests` | 通过分析 Tuist 测试洞察中的失败模式、识别根本原因并应用针对性修正来修复不稳定测试。 |
| `debug-generated-project` | 通过重现场景、在必要时从源码构建 Tuist，并分类判断问题是缺陷、配置错误还是需要团队介入，来调试 Tuist 生成项目的问题。 |
| `compare-gradle-builds` | 比较两次 Gradle 构建运行，以识别耗时回退、缓存变更和任务结果差异。可通过构建 ID、仪表盘 URL 或分支名称调用。 |

## 安装 {#installation}

安装 Tuist 技能的推荐方式是使用 [`skills`](https://github.com/vercel-labs/skills) CLI。它会自动检测你的编码智能体，并将 `SKILL.md` 文件放置在正确的位置。

### 安装所有技能

```bash
npx skills add tuist/agent-skills
```

交互式提示可让你选择要安装哪些技能以及为哪些智能体安装。

### 安装特定技能

```bash
npx skills add tuist/agent-skills --skill migrate
```

### 为特定智能体安装

```bash
npx skills add tuist/agent-skills -a claude-code
```

### 全局安装

添加 `-g` 标志，将技能安装到你的主目录中，以便在所有项目中可用：

```bash
npx skills add tuist/agent-skills -g
```

### 更新技能

```bash
npx skills update
```

### 非交互式（CI）

```bash
npx skills add tuist/agent-skills --all -y
```

### 手动安装 {#manual}

如果你不想使用 `skills` CLI，可以直接下载 `SKILL.md` 文件。为你想要的技能设置变量，然后运行 `curl` 为你的智能体运行该命令：

```bash
SKILL_NAME=tuist-migrate          # or tuist-generated-projects
SKILL_URL=https://tuist.dev/skills/migrate/SKILL.md  # or .../generated-projects/SKILL.md
```

::: code-group

```bash [Claude Code]
mkdir -p .claude/skills/$SKILL_NAME
curl -o .claude/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [Codex]
mkdir -p .codex/skills/$SKILL_NAME
curl -o .codex/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [Amp]
mkdir -p .agents/skills/$SKILL_NAME
curl -o .agents/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [OpenCode]
mkdir -p .opencode/skills/$SKILL_NAME
curl -o .opencode/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

:::
