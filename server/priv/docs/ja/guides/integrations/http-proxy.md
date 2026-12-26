---
{
  "title": "HTTPプロキシ",
  "titleTemplate": ":title | 統合 | ガイド | Tuist",
  "description": "HTTPS_PROXY または HTTP_PROXY が設定されている際に、Tuist が HTTP トラフィックを企業内プロキシ経由でルーティングする方法について解説します。"
}
---
# HTTPプロキシ {#http-proxy}

環境変数に `HTTPS_PROXY` または `HTTP_PROXY` が設定されている場合、Tuist は管理する HTTP 接続を自動的にそのプロキシ経由でルーティングします。これは追加の設定を必要とせず、Tuist CLI と Tuist Gradle プラグインの両方に適用されます。

この動作は `curl`、, `git`、およびその他の多くの開発ツールで使用されている規約に従っています。そのため、他のツール用にこれらの変数をすでに設定している環境であれば、Tuist も設定なしですぐに動作します。

## プロキシの対象 {#what-is-proxied}

Tuist が管理する HTTP クライアントのみがプロキシ経由でルーティングされます：

- キャッシュ、Previews、分析、および Registry のエンドポイント、
- および Gradle プラグインが Tuist サービスに対して行う呼び出し（リモートビルドキャッシュ、ビルドインサイト、テストインサイト、テスト隔離、テストシャーディング）です。

## 変数の参照順序 {#variable-lookup-order}

Tuist は以下の順序で最初の空でない値を読み取ります：

1. `HTTPS_PROXY`
2. `https_proxy`
3. `HTTP_PROXY`
4. `http_proxy`

値は `http://proxy.corp:8080` のような URL である必要があります。インライン認証情報（`http://user:password@proxy.corp:8080`）も認識されます。
