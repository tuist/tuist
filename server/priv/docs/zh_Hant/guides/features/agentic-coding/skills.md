---
{
  "title": "技能",
  "titleTemplate": ":title · 代理式程式設計 · 功能 · 指南 · Tuist",
  "description": "預先建構的技能，讓程式碼代理能夠執行常見的 Tuist 任務，例如專案遷移。"
}
---

# 技能

技能是為執行複雜、多步驟 Tuist 任務而預先建構的指令集。無須手動引導代理進行遷移或設定流程，只需安裝技能並讓代理自行處理。

如果你的程式碼代理支援外掛程式， <.localized_link href="/guides/features/agentic-coding/plugins">Tuist 外掛程式</.localized_link> 可以一併安裝這些技能與託管的 Model Context Protocol 伺服器。

## 可用技能

| 技能 | 說明 |
| --- | --- |
| `migrate` | 將現有 Xcode 專案遷移至 Tuist 生成的工作區，並提供建置與執行驗證、外部相依性對應以及遷移檢查清單。 |
| `generated-projects` | 引導 Tuist 生成工作區中的日常工作：生成、建置/測試指令以及可建置資料夾。 |
| `fix-flaky-tests` | 透過分析 Tuist 測試洞察中的失敗模式、找出根本原因並套用針對性修正，來修復不穩定測試。 |
| `debug-generated-project` | 透過重現場景、必要時從原始碼建置 Tuist，以及分類問題屬於錯誤、設定錯誤或需要團隊介入，來除錯 Tuist 生成專案的問題。 |
| `compare-gradle-builds` | 比較兩次 Gradle 建置執行，以識別執行時間退化、快取變更與任務結果差異。可透過建置 ID、儀表板 URL 或分支名稱來叫用。 |

## 安裝 {#installation}

安裝 Tuist 技能的建議方式是使用 [`skills`](https://github.com/vercel-labs/skills) CLI。它會自動偵測你的程式碼代理，並將 `SKILL.md` 檔案放置在正確的位置。

### 安裝所有技能

```bash
npx skills add tuist/agent-skills
```

互動式提示可讓你選擇要為哪些技能和代理進行安裝。

### 安裝特定技能

```bash
npx skills add tuist/agent-skills --skill migrate
```

### 為特定代理安裝

```bash
npx skills add tuist/agent-skills -a claude-code
```

### 全域安裝

新增 `-g` 旗標以將技能安裝在你的主目錄中，使其在所有專案中皆可用：

```bash
npx skills add tuist/agent-skills -g
```

### 更新技能

```bash
npx skills update
```

### 非互動式 (CI)

```bash
npx skills add tuist/agent-skills --all -y
```

### 手動安裝 {#manual}

如果你不想使用 `skills` CLI，可以直接下載 `SKILL.md` 檔案。設定所需技能的變數，並為你的代理執行 `curl` 指令：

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
