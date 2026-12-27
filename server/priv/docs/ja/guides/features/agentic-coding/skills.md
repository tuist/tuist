---
{
  "title": "Skills",
  "titleTemplate": ":title · エージェントコーディング · 機能 · ガイド · Tuist",
  "description": "プロジェクト移行などの一般的なTuistタスクをコードエージェントが実行できるようにするための、事前構築されたスキルです。"
}
---

# Skills

Skillsは、複雑で多段階のTuistタスクを実行するための事前構築された指示セットです。移行やセットアッププロセスを手動でエージェントに指示する代わりに、スキルをインストールしてエージェントに処理を任せることができます。

コードエージェントがプラグインをサポートしている場合、 <.localized_link href="/guides/features/agentic-coding/plugins">Tuistプラグイン</.localized_link> を使用して、これらのスキルとホストされたModel Context Protocolサーバーを一緒にインストールできます。

## 利用可能なスキル

| スキル | 説明 |
| --- | --- |
| `migrate` | 既存のXcodeプロジェクトを、ビルドと実行の検証、外部依存関係のマッピング、および移行チェックリストを備えたTuist生成のワークスペースに移行します。 |
| `generated-projects` | Tuist生成のワークスペースでの日常業務をガイドします: 生成、ビルド/テストコマンド、ビルド可能なフォルダ。 |
| `fix-flaky-tests` | Tuistのテストインサイトから失敗パターンを分析し、根本原因を特定して、ターゲットを絞った修正を適用することで、不安定なテストを修正します。 |
| `debug-generated-project` | シナリオを再現し、必要に応じてTuistをソースからビルドして、バグ、設定ミス、またはチームの入力が必要なものであるかをトリアージすることで、Tuist生成のプロジェクトの問題をデバッグします。 |
| `compare-gradle-builds` | 2つのGradleビルド実行を比較して、実行時間の後退、キャッシュの変更、およびタスク結果の違いを特定します。ビルドID、ダッシュボードURL、またはブランチ名で呼び出すことができます。 |

## インストール {#installation}

Tuistスキルをインストールする推奨方法は、 [`skills`](https://github.com/vercel-labs/skills) CLIを使用することです。コードエージェントを自動的に検出し、 `SKILL.md` ファイルを適切な場所に配置します。

### すべてのスキルをインストール

```bash
npx skills add tuist/agent-skills
```

対話型プロンプトを使用して、インストールするスキルとエージェントを選択できます。

### 特定のスキルをインストール

```bash
npx skills add tuist/agent-skills --skill migrate
```

### 特定のエージェント用にインストール

```bash
npx skills add tuist/agent-skills -a claude-code
```

### グローバルにインストール

追加するには、 `-g` フラグを使用して、スキルをホームディレクトリにインストールし、すべてのプロジェクトで利用できるようにします。

```bash
npx skills add tuist/agent-skills -g
```

### スキルを更新

```bash
npx skills update
```

### 非対話型 (CI)

```bash
npx skills add tuist/agent-skills --all -y
```

### 手動インストール {#manual}

CLIを使用しない場合は、 `skills` CLIを `SKILL.md` ファイルとして直接ダウンロードできます。必要なスキルの変数を設定し、 `curl` コマンドをエージェント用に実行します。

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
