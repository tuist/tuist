---
{
  "title": "プラグイン",
  "titleTemplate": ":title · エージェントコーディング · 機能 · ガイド · Tuist",
  "description": "Cursor用Tuistプラグイン、またはベンダーニュートラルなAgent Pluginsパッケージをインストールします。"
}
---

# プラグイン

Tuistは、エージェントスキルとホスト型MCPサーバーをプラグインとしてパッケージ化しているため、両方を一緒にインストールできます。お使いのコーディングエージェントに合ったパッケージを選択してください。

## Claude Code

Tuistの [Tuist Claude Codeマーケットプレイス](https://github.com/tuist/claude-plugin) は、Tuistプラグインを次の方法でインストールできるようパッケージ化しています:

```bash
claude plugin marketplace add tuist/claude-plugin
claude plugin install tuist@tuist-plugins
```

このプラグインはTuistスキルを提供し、Claude Codeをホスト型MCPサーバーに接続します。

## Cursor

インストール: [Cursor用Tuistプラグイン](https://github.com/tuist/cursor-plugin) を次の場所から: [Cursor Marketplace](https://cursor.com/marketplace):

1. 開く **カスタマイズ** をCursorのサイドバーで開きます。
2. 検索: **Tuist**.
3. 選択: **インストール**, し、現在のプロジェクト用にインストールするか、ユーザーアカウント用にインストールするかを選択します。

次のコマンドを入力して `/add-plugin` Cursorで同じインストールフローを開くこともできます。このプラグインはTuistスキルを提供し、Cursorをホスト型MCPサーバーに接続します。

組織でCursorマーケットプレイスを管理している場合は、 `https://github.com/tuist/cursor-plugin` をまず **Settings → Plugins → Team Marketplaces → Import Marketplace** からインポートしてください。

## その他のコーディングエージェント

Tuistの [Tuist Agent Plugin](https://github.com/tuist/agent-plugin) は、オープンでベンダーニュートラルな [Agent Plugins](https://agent-plugins.org/) 標準に準拠しています。互換性のあるクライアントをリポジトリに向けるには、プラグインディレクトリのインストールまたは参照に関するそのクライアントの指示に従ってください:

```bash
git clone https://github.com/tuist/agent-plugin.git
```

これはTuistスキルをインストールし、 `https://tuist.dev/mcp` をリモートMCPサーバーとして登録します。Agent Pluginsをまだサポートしていないクライアントの場合は、 <.localized_link href="/guides/features/agentic-coding/skills">スキル</.localized_link> をインストールするか、 <.localized_link href="/guides/features/agentic-coding/mcp">MCPサーバー</.localized_link> を個別に設定します。

## 認証

ほとんどのスキルはTuist CLIを利用するため、エージェントにプロジェクトデータへのアクセスを要求する前に、一度認証を済ませておいてください：

```bash
tuist auth login
```

ホスト型MCPサーバーは、必要に応じて独自のサインインを要求します。詳しくは <.localized_link href="/guides/features/agentic-coding/mcp">MCPガイド</.localized_link> のクライアント固有のセットアップおよび認証の詳細を参照してください。
