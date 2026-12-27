---
{
  "title": "サーバー",
  "titleTemplate": ":title · コード · コントリビューター · Tuist",
  "description": "Tuist Serverに貢献する。"
}
---
# サーバー {#server}

ソース: [github.com/tuist/tuist/tree/main/server](https://github.com/tuist/tuist/tree/main/server)

## 目的 {#what-it-is-for}

このサーバーは、認証、アカウントとプロジェクト、キャッシュストレージ、インサイト、プレビュー、レジストリ、統合（GitHub、Slack、SSO）など、Tuistのサーバー側機能を支えています。PostgresとClickHouseを使用するPhoenix/Elixirアプリケーションです。

## 貢献方法 {#how-to-contribute}

サーバーへの貢献には、CLA（`server/CLA.md`).

### ローカルセットアップ {#set-up-locally}

```bash
cd server
mise install

# Dependencies
brew services start postgresql@16
mise run clickhouse:start

# Install dependencies + set up the database
mise run install

# Run the server
mise run dev
```

開く `http://localhost:8080` ブラウザで開きます。開発環境では、ログインページに **テストユーザーとしてログイン** ボタンがあり、事前に作成されたアカウント（`tuistrocks@tuist.dev` / `tuistrocks`).

> [!NOTE]
> ファーストパーティの開発者は、fnox経由で1Passwordから開発用シークレットを読み込みます - `mise run dev` はサーバーを `fnox exec` ( `server/fnox.toml`）。外部のコントリビューターは1Passwordへのアクセスを必要としません。サーバーはそれなしでローカルで実行されます。OAuth、Stripe、その他のサードパーティ統合は無効になりますが、コア機能は動作します。

### ローカルHelmテスト {#local-helm-testing}

ローカルマシンでフルスタックを起動するには、次のものを使用します。 [kind](https://kind.sigs.k8s.io/) および同梱のmiseタスクを使用します。これにより、Dockerイメージがローカルにビルドされ、kindクラスターが作成され、チャートがインストールされ、すべてのサービスが自動的にポートフォワードされます:

```bash
# Deploy everything (builds images from source)
mise run helm:up --license "YOUR_LICENSE_KEY"

# Include the observability stack (Grafana, Prometheus, Loki, Tempo)
mise run helm:up --license "YOUR_LICENSE_KEY" --observability

# Check status
mise run helm:status

# Tear down
mise run helm:down
```

**前提条件:** `docker`, `kind`, `helm`、および `kubectl`.

### テストとフォーマット {#tests-and-formatting}

- テスト: `mix test`
- フォーマット: `mise run format`
