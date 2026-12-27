---
{
  "title": "技能",
  "titleTemplate": ":title · 代理程式編程 · 功能 · 指南 · Tuist",
  "description": "預先建立嘅技能，讓編程代理執行常見嘅 Tuist 任務，例如專案遷移。"
}
---

# 技能

技能係預先建立嘅指令集，用於執行複雜、多步驟嘅 Tuist 任務。你無需手動引導代理程式進行遷移或設定，只需安裝技能，然後讓代理程式自動處理。

如果你嘅編程代理支援外掛程式， <.localized_link href="/guides/features/agentic-coding/plugins">Tuist 外掛程式</.localized_link> 可以一併安裝呢啲技能同託管嘅 Model Context Protocol 伺服器。

## 可用技能

| 技能 | 描述 |
| --- | --- |
| `migrate` | 將現有 Xcode 專案遷移至 Tuist 生成嘅工作區，包含建置與執行驗證、外部依賴項對應，以及遷移檢查清單。 |
| `generated-projects` | 指導 Tuist 生成工作區中嘅日常工作：生成、建置/測試指令，以及可建置資料夾。 |
| `fix-flaky-tests` | 透過分析 Tuist 測試洞察中嘅失敗模式來修復不穩定測試，識別根本原因並套用針對性修正。 |
| `debug-generated-project` | 透過重現場景、必要時從原始碼建置 Tuist，以及判斷問題係錯誤、設定錯誤定係需要團隊介入，來除錯 Tuist 生成專案嘅問題。 |
| `compare-gradle-builds` | 比較兩次 Gradle 建置執行，以識別耗時倒退、快取變更同任務結果差異。可以透過建置 ID、儀表板 URL 或分支名稱來觸發。 |

## 安裝 {#installation}

安裝 Tuist 技能嘅建議方法係使用 [`skills`](https://github.com/vercel-labs/skills) CLI。它會自動偵測你嘅編程代理，並將 `SKILL.md` 檔案放置喺正確嘅位置。

### 安裝所有技能

```bash
npx skills add tuist/agent-skills
```

互動式提示可讓你選擇要安裝邊啲技能同代理程式。

### 安裝特定技能

```bash
npx skills add tuist/agent-skills --skill migrate
```

### 為特定代理程式安裝

```bash
npx skills add tuist/agent-skills -a claude-code
```

### 全域安裝

加入 `-g` 旗標以將技能安裝到你嘅主目錄，使其喺所有專案中都可用：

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

如果你不想使用 `skills` CLI，可以直接下載 `SKILL.md` 檔案。設定你想要嘅技能變數，然後執行 `curl` 然後為你嘅代理程式執行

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
