---
{
  "title": "Struoのビルドインサイト",
  "titleTemplate": ":title · ビルドインサイト · 機能 · ガイド · Tuist",
  "description": "Struoの実行をリアルタイムで追跡し、Tuistダッシュボードでアクション、所要時間、失敗、キャッシュの判断を確認できます。"
}
---
# Struoのビルドインサイト {#struo-build-insights}

<a id="once-build-insights"></a>

Struoは実行中にランをTuistへストリーミングするため、最終的なCIログを待たずに進行状況を追跡できます。実行開始時に出力されるダッシュボードのリンクを開き、グラフ、アクションのステータス、キャッシュの判断を確認してください。

> [!IMPORTANT]
> **前提条件**
>
> - 完了 <.localized_link href="/guides/get-started/struo-project">Struoの始め方</.localized_link> し、Struoを実行するマシンを認証します。

## ビルドのレポート {#report-your-builds}

Struoのコマンドを引き続き使用してください:

```bash
struo build MyApplication
```

ライブレポートはベストエフォートです。レポートエンドポイントが利用できない場合やセッションが期限切れになった場合でも、ビルドは失敗しません。再度サインインするには `struo auth login --provider tuist` セッションが期限切れになった場合。

## ダッシュボードの表示内容 {#what-the-dashboard-shows}

次の画面を **「ビルド」** と **「ビルドラン」** を使用して、時間、ブランチ、ローカルまたはCI環境をまたいでランを比較します。各ランには以下の情報が含まれる場合があります:

- リクエストされたコマンド、ステータス、開始時間、および所要時間。
- Struoのバージョンとレポートされたホスト情報。
- アクションとその依存関係、ステータス、所要時間、およびキャッシュの結果。
- レポートされたアクションのエラー。
- クライアントによってレポートされた場合の、Gitブランチ、コミット、およびCIコンテキスト。

アクションを検索およびフィルタリングして、失敗した処理や遅い処理を見つけます。レポートされたアクション名とソースファイルは、処理をコードに紐付けるのに役立ちます。古いクライアントでは提供される詳細が少なくなる場合があります。キャッシュまたはスキップされたアクションは実行された処理ではなく、タイミング情報が欠落しているからといってゼロ時間の実行を意味するわけではありません。

Tuistは現在、Struoの生のアクションログストリームを取り込んでいません。完全なプロセス出力についてはCIログを保持してください。ランのサマリーと構造化されたエラーは、それらのログの代わりにはなりません。

次の **「キャッシュ」** 」ビューは、アクションの判断とコンテンツオブジェクトの転送を分離します。詳細については <.localized_link href="/guides/features/cache/struo">「Struoキャッシュ」</.localized_link> 」を参照して、キャッシュアクティビティを解釈してください。

## 「テスト」 {#tests}

テストコマンドもStruoランを生成します。レポートされたスイートとケースは **「テスト」**; 」に表示されます。ホストされたシャードは、結合されたテストランもパブリッシュします。詳細については <.localized_link href="/guides/features/test-insights/struo">「Struoテストインサイト」</.localized_link>.

## コーディングエージェントとGrafana {#coding-agents-and-grafana}

次の <.localized_link href="/guides/features/agentic-coding/mcp#struo-runs">「Model Context Protocolツール」</.localized_link> 」を使用すると、エージェントがStruoランを一覧表示し、ランのアクションとキャッシュの合計を読み取ることができます。同じ読み取りはHTTP API経由でも利用できます。

次の <.localized_link href="/guides/integrations/grafana">Grafana統合</.localized_link> 確定されたStruoのビルドヘルスメトリクス用です。Struoは現在、キャッシュによる時間短縮量を報告しないため、その計測値はゼロではなく利用不可となります。
