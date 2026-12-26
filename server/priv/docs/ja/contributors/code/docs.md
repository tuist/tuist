---
{
  "title": "ドキュメント",
  "titleTemplate": ":title · コード · コントリビューター · Tuist",
  "description": "Tuistドキュメントサイトへのコントリビュート"
}
---
# ドキュメント {#docs}

ソース: [github.com/tuist/tuist/tree/main/server/priv/docs](https://github.com/tuist/tuist/tree/main/server/priv/docs)

## 目的 {#what-it-is-for}

ドキュメントサイトはTuistの製品およびコントリビューター向けドキュメントをホストしています。これはPhoenixアプリケーションであるTuistサーバーの一部であり、配下のMarkdownページをレンダリングします。 `server/priv/docs/en` で `/docs`.

## コントリビュート方法 {#how-to-contribute}

以下の配下にある英語のページを編集します `server/priv/docs/en`。翻訳は別途管理されるため、他のロケールディレクトリは編集しないでください。サイドバーは以下で定義されています `server/lib/tuist/docs_sidebar.ex`。新しいページはここに追加し、読者が閲覧できるようにします。

複数のページで同じテキストを共有する場合、たとえばビルドシステム間で同じセクションを共有する場合は、名前が以下で始まるファイルに保存します `_` 。それらのページの隣に配置し、以下でインクルードします `@snippet:` HTMLコメントでファイルを参照します。不安定なテストのページがそうしているように。以下で始まるファイルは `_` 自体はページとして公開されません。

### ローカル環境のセットアップ {#set-up-locally}

サーバーを以下のディレクトリから実行します `server` 。そのディレクトリの [セットアップ手順](https://github.com/tuist/tuist/blob/main/server/AGENTS.md):

```bash
cd server
mise install
mise run dev
```

次に、以下を開きます [http://localhost:8080/en/docs](http://localhost:8080/en/docs).

### 自動生成コンテンツ {#generated-content}

CLIリファレンスは最新のCLIリリースのコマンド仕様から生成されるため、ローカルでビルドする必要はありません。

ProjectDescription APIリファレンスは、DocCサイトとして別途以下でホストされています [projectdescription.tuist.dev](https://projectdescription.tuist.dev)。ローカルでビルドするには、以下を実行します `mise run docs:project-description` リポジトリのルートから実行します。
