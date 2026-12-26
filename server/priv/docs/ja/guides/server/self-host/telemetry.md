---
{
  "title": "テレメトリ",
  "titleTemplate": ":title | セルフホスティング | サーバー | ガイド | Tuist",
  "description": "Prometheusメトリクス、OpenTelemetryトレース、ログ転送によるTuistサーバーの監視。"
}
---
# テレメトリ {#telemetry}

Tuistは、相互に補完する3つのオブザーバビリティシグナルを提供します。 **メトリクス** （Prometheus）、 **トレース** （OpenTelemetry）、および **ログ** （Loki互換）。これら3つはすべてオプションであり、個別に有効化できます。

## 分散トレーシング（OpenTelemetry） {#opentelemetry}

Tuistは [OpenTelemetry](https://opentelemetry.io/) を分散トレーシング用にサポートしています。有効にすると、サーバーはHTTPリクエスト（PhoenixおよびBandit）、データベースクエリ（Ecto）、送信HTTP呼び出し（Finch）、およびBroadwayメッセージ処理のトレースを出力します。これらのトレースにより、リクエストのレイテンシを理解し、遅いクエリを特定し、サービス間でリクエストを追跡できます。

### 設定 {#opentelemetry-configuration}

トレースのエクスポートを有効にするには、次の環境変数を設定します。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | OpenTelemetryコレクターのgRPCエンドポイント（例：Grafana Alloy、Jaeger、またはその他のOTLP互換コレクター） | いいえ | | `http://localhost:4317` |

この変数が設定されていない場合、トレーシングは無効になり、オーバーヘッドは発生しません。

### 計装済みライブラリ {#opentelemetry-instrumented-libraries}

トレーシングを有効にすると、次のライブラリが自動的に計装されます。

- **Bandit** -- HTTPサーバー接続スパン
- **Phoenix** -- リクエストライフサイクルスパン（コントローラーアクション、LiveView）
- **Ecto** -- クエリメタデータを含むデータベースクエリスパン
- **Finch** -- 送信HTTPクライアントリクエストスパン
- **Broadway** -- メッセージ処理パイプラインスパン

### Grafana Alloyを使用したセットアップ例 {#opentelemetry-alloy-example}

もし [Grafana Alloy](https://grafana.com/docs/alloy/latest/) をコレクターとして使用する場合、OTLPトレースを受信し、トレーシングバックエンド（例：Grafana Cloud Tempo）に転送するように設定します。

```alloy
otelcol.receiver.otlp "default" {
  grpc {
    endpoint = "0.0.0.0:4317"
  }
  output {
    traces = [otelcol.exporter.otlp.your_backend.input]
  }
}
```

次に、`TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` をAlloyインスタンスを指すように設定します。例：`http://alloy:4317`.

## ログの転送（Loki） {#log-forwarding}

Tuistはアプリケーションログを [Loki](https://grafana.com/oss/loki/)互換のエンドポイントに転送できます。これにより、メトリクスやトレースとログを一元化し、包括的なオブザーバビリティを実現できます。ログはLoki HTTP push API（`/loki/api/v1/push`）経由でプッシュされ、`app`、, `env`、`level`のラベルが含まれます。.

### 設定 {#log-forwarding-configuration}

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_LOKI_URL` | Loki互換のpush APIエンドポイントのベースURL | いいえ | | `http://localhost:3100` |

この変数が設定されていない場合、ログ転送は無効になります。

### Grafana Alloyを使用したセットアップ例 {#log-forwarding-alloy-example}

Grafana Alloyは、その [`loki.source.api`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.api/) コンポーネントを使用してローカルログリレーとして機能させることができます。

```alloy
loki.source.api "default" {
  http {
    listen_address = "0.0.0.0"
    listen_port    = 3100
  }
  forward_to             = [loki.write.your_backend.receiver]
  use_incoming_timestamp = true
}

loki.write "your_backend" {
  endpoint {
    url = "https://your-loki-instance/loki/api/v1/push"
    basic_auth {
      username = "your-username"
      password = "your-password"
    }
  }
}
```

次に、`TUIST_LOKI_URL=http://alloy:3100`を設定します。.

push APIを公開しているLokiインスタンスがある場合は、`TUIST_LOKI_URL`を直接そのインスタンスに向けることもできます。

## Prometheusメトリクス {#prometheus-metrics}

Tuistサーバーが収集したメトリクスは、 [Prometheus](https://prometheus.io/) や、 [Grafana](https://grafana.com/) などの可視化ツールを使用して、ニーズに合わせたカスタムダッシュボードを作成できます。Prometheusメトリクスは、ポート9091の`/metrics`エンドポイント経由で提供されます。Prometheusの [scrape_interval](https://prometheus.io/docs/introduction/first_steps/#configuring-prometheus) は10_000秒未満に設定する必要があります（オブザーバビリティとメトリクス取り込みコストのバランスを取るため、30秒を推奨します）。

## リアルユーザーモニタリング {#real-user-monitoring}

Tuistは、 [Grafana Faro](https://grafana.com/oss/faro/) Web SDKを使用して、マーケティングサイト、ドキュメント、ダッシュボードのブラウザパフォーマンスをレポートできます。これは提供されるJavaScriptにバンドルされており、Core Web Vitals（Largest Contentful Paintを含む）、未捕捉のエラー、ページビューをキャプチャし、 [Faroレシーバー](https://grafana.com/docs/alloy/latest/reference/components/faro/faro.receiver/) に送信します。たとえば、LokiとTempoに転送するGrafana Alloyの`faro.receiver`コンポーネントなどです。

### 設定 {#real-user-monitoring-configuration}

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_FARO_COLLECTOR_URL` | ブラウザがFaroペイロードを送信するURL | いいえ | | `/-/faro` |

> [!NOTE]
> Real user monitoringは、`TUIST_FARO_COLLECTOR_URL`が設定されている場合にのみ有効になります。設定されていない場合、ブラウザのテレメトリは収集されず、サードパーティのスクリプトも読み込まれません。

`/-/faro`のような同一オリジンのパスを使用すると、クロスオリジンリクエストを回避し、ブラウザのContent Security Policyをそのまま維持できます。ingress経由でFaro receiverを指定してください。

### 収集されるデータ {#real-user-monitoring-collected}

- **Web vitals**: LCP、CLS、INP、FCP、およびTTFB。ブラウザによって自動的にキャプチャされます
- **ページビュー**: ページの読み込み時およびPhoenix LiveViewのナビゲーション時に記録されます
- **ビュー**: 各ペイロードには、生成元のセクション（`marketing`, `docs`, 、`dashboard`、または`api-docs`）が含まれます
- **エラー**: 未キャッチの例外と未処理のPromise拒否

### プライバシーに関する考慮事項 {#real-user-monitoring-privacy}

- ユーザーの識別情報は付与されません。ペイロードにユーザーID、メールアドレス、アカウント情報は含まれません
- セッションは訪問をまたいで永続化されないため、ブラウザストレージには何も書き込まれません
- コンソールキャプチャはオフになっているため、アプリケーションのログ出力がブラウザから送信されることはありません

## Elixirのメトリクス {#elixir-metrics}

デフォルトでは、Elixirランタイム、BEAM、Elixir、および使用しているライブラリの一部のメトリクスが含まれます。以下は確認できるメトリクスの一部です。

- [Application](https://hexdocs.pm/prom_ex/PromEx.Plugins.Application.html)
- [BEAM](https://hexdocs.pm/prom_ex/PromEx.Plugins.Beam.html)
- [Phoenix](https://hexdocs.pm/prom_ex/PromEx.Plugins.Phoenix.html)
- [Phoenix LiveView](https://hexdocs.pm/prom_ex/PromEx.Plugins.PhoenixLiveView.html)
- [Ecto](https://hexdocs.pm/prom_ex/PromEx.Plugins.Ecto.html)
- [Oban](https://hexdocs.pm/prom_ex/PromEx.Plugins.Oban.html)

利用可能なメトリクスとその使用方法については、それらのページを確認することをお勧めします。

## Runsメトリクス {#runs-metrics}

Tuist Runsに関連するメトリクスのセット。

### `tuist_runs_total`（カウンター） {#tuist_runs_total-counter}

Tuist Runsの総数

#### タグ {#tuist-runs-total-tags}

| タグ | 説明 |
|--- | ---- |
| `name` | 実行された`tuist`コマンドの名前。`build`など, `test`など |
| `is_ci` | 実行者がCIか開発者のマシンかを示すブール値。 |
| `status` | `success`の場合は`0`, `failure`の場合は`1`. |

### `tuist_runs_duration_milliseconds`（ヒストグラム） {#tuist_runs_duration_milliseconds-histogram}

各tuist実行の合計時間（ミリ秒）。

#### タグ {#tuist-runs-duration-miliseconds-tags}

| タグ | 説明 |
|--- | ---- |
| `name` | 実行された`tuist`コマンドの名前。`build`など, `test`など |
| `is_ci` | 実行者がCIか開発者のマシンかを示すブール値。 |
| `status` | `success`の場合は`0`, `failure`の場合は`1`. |

## キャッシュメトリクス {#cache-metrics}

Tuist Cacheに関するメトリクス群。

### `tuist_cache_events_total`（カウンター） {#tuist_cache_events_total-counter}

バイナリキャッシュイベントの総数。

#### タグ {#tuist-cache-events-total-tags}

| タグ | 説明 |
|--- | ---- |
| `event_type` | `local_hit`、, `remote_hit`、または`miss`のいずれか. |

### `tuist_cache_uploads_total`（カウンター） {#tuist_cache_uploads_total-counter}

バイナリキャッシュへのアップロード数。

### `tuist_cache_uploaded_bytes`（合計） {#tuist_cache_uploaded_bytes-sum}

バイナリキャッシュにアップロードされたバイト数。

### `tuist_cache_downloads_total`（カウンター） {#tuist_cache_downloads_total-counter}

バイナリキャッシュのダウンロード数。

### `tuist_cache_downloaded_bytes`（合計） {#tuist_cache_downloaded_bytes-sum}

バイナリキャッシュからダウンロードされたバイト数。

---

## Previewsメトリクス {#previews-metrics}

Previews機能に関するメトリクス群。

### `tuist_previews_uploads_total`（合計） {#tuist_previews_uploads_total-counter}

アップロードされたプレビューの総数。

### `tuist_previews_downloads_total`（合計） {#tuist_previews_downloads_total-counter}

ダウンロードされたプレビューの総数。

---

## ストレージメトリクス {#storage-metrics}

リモートストレージ（s3など）へのアーティファクト保存に関するメトリクス群。

> [!TIP]
> これらのメトリクスは、ストレージ操作のパフォーマンスを理解し、潜在的なボトルネックを特定するのに役立ちます。


### `tuist_storage_get_object_size_size_bytes`（ヒストグラム） {#tuist_storage_get_object_size_size_bytes-histogram}

リモートストレージから取得されたオブジェクトのサイズ（バイト）。

#### タグ {#tuist-storage-get-object-size-size-bytes-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |


### `tuist_storage_get_object_size_duration_miliseconds` (ヒストグラム) {#tuist_storage_get_object_size_duration_miliseconds-histogram}

リモートストレージからオブジェクトサイズを取得するのにかかった時間（ミリ秒）

#### タグ {#tuist-storage-get-object-size-duration-miliseconds-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |


### `tuist_storage_get_object_size_count` (カウンター) {#tuist_storage_get_object_size_count-counter}

リモートストレージからオブジェクトサイズが取得された回数

#### タグ {#tuist-storage-get-object-size-count-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |

### `tuist_storage_delete_all_objects_duration_milliseconds` (ヒストグラム) {#tuist_storage_delete_all_objects_duration_milliseconds-histogram}

リモートストレージからすべてのオブジェクトを削除するのにかかった時間（ミリ秒）

#### タグ {#tuist-storage-delete-all-objects-duration-milliseconds-tags}

| タグ | 説明 |
|--- | ---- |
| `project_slug` | オブジェクトが削除されるプロジェクトのプロジェクトスラッグ |


### `tuist_storage_delete_all_objects_count` (カウンター) {#tuist_storage_delete_all_objects_count-counter}

リモートストレージからすべてのプロジェクトオブジェクトが削除された回数

#### タグ {#tuist-storage-delete-all-objects-count-tags}

| タグ | 説明 |
|--- | ---- |
| `project_slug` | オブジェクトが削除されるプロジェクトのプロジェクトスラッグ |


### `tuist_storage_multipart_start_upload_duration_milliseconds` (ヒストグラム) {#tuist_storage_multipart_start_upload_duration_milliseconds-histogram}

リモートストレージへのアップロードを開始するのにかかった時間（ミリ秒）

#### タグ {#tuist-storage-multipart-start-upload-duration-milliseconds-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |

### `tuist_storage_multipart_start_upload_duration_count` (カウンター) {#tuist_storage_multipart_start_upload_duration_count-counter}

リモートストレージへのアップロードが開始された回数

#### タグ {#tuist-storage-multipart-start-upload-duration-count-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |


### `tuist_storage_get_object_as_string_duration_milliseconds` (ヒストグラム) {#tuist_storage_get_object_as_string_duration_milliseconds-histogram}

リモートストレージからオブジェクトを文字列として取得するのにかかった時間（ミリ秒）

#### タグ {#tuist-storage-get-object-as-string-duration-milliseconds-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |

### `tuist_storage_get_object_as_string_count` (count) {#tuist_storage_get_object_as_string_count-count}

リモートストレージからオブジェクトを文字列として取得した回数。

#### タグ {#tuist-storage-get-object-as-string-count-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |


### `tuist_storage_check_object_existence_duration_milliseconds` (histogram) {#tuist_storage_check_object_existence_duration_milliseconds-histogram}

リモートストレージ内のオブジェクトの存在確認にかかった時間（ミリ秒）。

#### タグ {#tuist-storage-check-object-existence-duration-milliseconds-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |

### `tuist_storage_check_object_existence_count` (count) {#tuist_storage_check_object_existence_count-count}

リモートストレージ内のオブジェクトの存在を確認した回数。

#### タグ {#tuist-storage-check-object-existence-count-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |

### `tuist_storage_generate_download_presigned_url_duration_milliseconds` (histogram) {#tuist_storage_generate_download_presigned_url_duration_milliseconds-histogram}

リモートストレージ内のオブジェクトのダウンロード用署名付きURLを生成するためにかかった時間（ミリ秒）。

#### タグ {#tuist-storage-generate-download-presigned-url-duration-milliseconds-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |


### `tuist_storage_generate_download_presigned_url_count` (count) {#tuist_storage_generate_download_presigned_url_count-count}

リモートストレージ内のオブジェクトのダウンロード用署名付きURLを生成した回数。

#### タグ {#tuist-storage-generate-download-presigned-url-count-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |

### `tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds` (histogram) {#tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds-histogram}

リモートストレージ内のオブジェクトのパートアップロード用署名付きURLを生成するためにかかった時間（ミリ秒）。

#### タグ {#tuist-storage-multipart-generate-upload-part-presigned-url-duration-milliseconds-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |
| `part_number` | アップロード対象オブジェクトのパート番号。 |
| `upload_id` | マルチパートアップロードのアップロードID。 |

### `tuist_storage_multipart_generate_upload_part_presigned_url_count` (count) {#tuist_storage_multipart_generate_upload_part_presigned_url_count-count}

リモートストレージ内のオブジェクトに対して、パートアップロード用の署名付きURLが生成された回数。

#### タグ {#tuist-storage-multipart-generate-upload-part-presigned-url-count-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |
| `part_number` | アップロード対象オブジェクトのパート番号。 |
| `upload_id` | マルチパートアップロードのアップロードID。 |

### `tuist_storage_multipart_complete_upload_duration_milliseconds` (histogram) {#tuist_storage_multipart_complete_upload_duration_milliseconds-histogram}

リモートストレージへのアップロード完了までの所要時間（ミリ秒）。

#### タグ {#tuist-storage-multipart-complete-upload-duration-milliseconds-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |
| `upload_id` | マルチパートアップロードのアップロードID。 |


### `tuist_storage_multipart_complete_upload_count` (count) {#tuist_storage_multipart_complete_upload_count-count}

リモートストレージへのアップロードが完了した総回数。

#### タグ {#tuist-storage-multipart-complete-upload-count-tags}

| タグ | 説明 |
|--- | ---- |
| `object_key` | リモートストレージ内のオブジェクトのルックアップキー。 |
| `upload_id` | マルチパートアップロードのアップロードID。 |

---

## 認証メトリクス {#authentication-metrics}

認証に関連するメトリクスのセット。

### `tuist_authentication_token_refresh_error_total` (counter) {#tuist_authentication_token_refresh_error_total-counter}

トークン更新エラーの総数。

#### タグ {#tuist-authentication-token-refresh-error-total-tags}

| タグ | 説明 |
|--- | ---- |
| `cli_version` | エラーが発生したTuist CLIのバージョン。 |
| `reason` | `invalid_token_type` や `invalid_token` などのトークン更新エラーの理由. |

---

## プロジェクトメトリクス {#projects-metrics}

プロジェクトに関連するメトリクスのセット。

### `tuist_projects_total` (last_value) {#tuist_projects_total-last_value}

プロジェクトの総数。

---

## アカウントメトリクス {#accounts-metrics}

アカウント（ユーザーと組織）に関連するメトリクスのセット。

### `tuist_accounts_organizations_total` (last_value) {#tuist_accounts_organizations_total-last_value}

組織の総数

### `tuist_accounts_users_total` (last_value) {#tuist_accounts_users_total-last_value}

ユーザーの総数


## データベースメトリクス {#database-metrics}

データベース接続に関連するメトリクスのセット

リポジトリプールのメトリクスは内部で100msごとにサンプリングされ、`/metrics` でPrometheusに公開されます。以下の `last_value` メトリクスは、スクレイプ時の最新のプール状態を示します。後述の負荷メトリクスは、それらの100msサンプルから導出された合計値であり、次のスクレイプ前に回復する場合でも、短い飽和期間をより簡単に見つけることができます。

### `tuist_repo_pool_checkout_queue_length` (last_value) {#tuist_repo_pool_checkout_queue_length-last_value}

データベース接続に割り当てられるのを待ってキューに溜まっているデータベースクエリの数

#### タグ {#tuist_repo_pool_checkout_queue_length-tags}

| タグ | 説明 |
|--- | ---- |
| `repo` | メトリクスを出力したリポジトリ（`postgres` など）, `clickhouse_read` または `clickhouse_write`. |
| `database` | バックエンドのデータベースタイプ（`postgres` や `clickhouse` など）. |

### `tuist_repo_pool_ready_conn_count` (last_value) {#tuist_repo_pool_ready_conn_count-last_value}

データベースクエリに割り当てられる準備ができているデータベース接続の数

#### タグ {#tuist_repo_pool_ready_conn_count-tags}

| タグ | 説明 |
|--- | ---- |
| `repo` | メトリクスを出力したリポジトリ（`postgres` など）, `clickhouse_read` または `clickhouse_write`. |
| `database` | バックエンドのデータベースタイプ（`postgres` や `clickhouse` など）. |

### `tuist_repo_pool_size` (last_value) {#tuist_repo_pool_size-last_value}

プール内の設定済み接続数

#### タグ {#tuist_repo_pool_size-tags}

| タグ | 説明 |
|--- | ---- |
| `repo` | メトリクスを出力したリポジトリ（`postgres` など）, `clickhouse_read` または `clickhouse_write`. |
| `database` | バックエンドのデータベースタイプ（`postgres` や `clickhouse` など）. |

### `tuist_repo_pool_checkout_queue_total_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_total_samples_sum-sum}

実行されたリポジトリプールポーリングの総数（ポーリングごとに1ずつ増加）。ビジー状態または枯渇状態の割合を計算する際の分母として使用します: `rate(busy_samples) / rate(total_samples)` または `rate(starved_samples) / rate(total_samples)`.

#### タグ {#tuist_repo_pool_checkout_queue_total_samples_sum-tags}

| タグ | 説明 |
|--- | ---- |
| `repo` | メトリクスを出力したリポジトリ（`postgres` など）, `clickhouse_read` または `clickhouse_write`. |
| `database` | バックエンドのデータベースタイプ（`postgres` や `clickhouse` など）. |

### `tuist_repo_pool_checkout_queue_observed_sum` (sum) {#tuist_repo_pool_checkout_queue_observed_sum-sum}

リポジトリプールポーリングの観測で記録された、キューに入れられたチェックアウトリクエストの合計。最新のキュー長のサンプルだけでは見えないような、プールの競合の短いバーストを検出するのに役立ちます。

#### タグ {#tuist_repo_pool_checkout_queue_observed_sum-tags}

| タグ | 説明 |
|--- | ---- |
| `repo` | メトリクスを出力したリポジトリ（`postgres` など）, `clickhouse_read` または `clickhouse_write`. |
| `database` | バックエンドのデータベースタイプ（`postgres` や `clickhouse` など）. |

### `tuist_repo_pool_checkout_queue_busy_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_busy_samples_sum-sum}

データベースのチェックアウトリクエストが少なくとも1つキューで待機していた、リポジトリプールのポーリング回数。

#### タグ {#tuist_repo_pool_checkout_queue_busy_samples_total-tags}

| タグ | 説明 |
|--- | ---- |
| `repo` | メトリクスを出力したリポジトリ（`postgres` など）, `clickhouse_read` または `clickhouse_write`. |
| `database` | バックエンドのデータベースタイプ（`postgres` や `clickhouse` など）. |

### `tuist_repo_pool_checkout_queue_starved_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_starved_samples_sum-sum}

チェックアウトリクエストがキューに追加され、利用可能な接続がなかったリポジトリプールのポーリング回数。この値が継続的に増加する場合、通常はプールが飽和状態であることを示しています。

#### タグ {#tuist_repo_pool_checkout_queue_starved_samples_total-tags}

| タグ | 説明 |
|--- | ---- |
| `repo` | メトリクスを出力したリポジトリ（`postgres` など）, `clickhouse_read` または `clickhouse_write`. |
| `database` | バックエンドのデータベースタイプ（`postgres` や `clickhouse` など）. |

### `tuist_repo_pool_db_connection_connected` (counter) {#tuist_repo_pool_db_connection_connected-counter}

データベースに確立された接続数。

### `tuist_repo_pool_db_connection_disconnected` (counter) {#tuist_repo_pool_db_connection_disconnected-counter}

データベースから切断された接続数。

#### タグ {#tuist_repo_pool_db_connection_connected_and_disconnected-tags}

| タグ | 説明 |
|--- | ---- |
| `tag` | メトリクスを出力したリポジトリを識別する、DBConnectionリスナーのタグ。 |

## HTTPメトリクス {#http-metrics}

TuistがHTTP経由で他のサービスと通信する際の一連のメトリクス。

### `tuist_http_request_count` (counter) {#tuist_http_request_count-last_value}

送信されたHTTPリクエストの数。

### `tuist_http_request_duration_nanoseconds_sum` (sum) {#tuist_http_request_duration_nanoseconds_sum-last_value}

送信リクエストの処理時間の合計（接続の割り当てを待機していた時間を含む）。

### `tuist_http_request_duration_nanoseconds_bucket` (distribution) {#tuist_http_request_duration_nanoseconds_bucket-distribution}
送信リクエストの処理時間の分布（接続の割り当てを待機していた時間を含む）。

### `tuist_http_queue_count` (counter) {#tuist_http_queue_count-counter}

プールから取得されたリクエスト数。

### `tuist_http_queue_duration_nanoseconds_sum` (sum) {#tuist_http_queue_duration_nanoseconds_sum-sum}

プールから接続を取得するのにかかる時間。

### `tuist_http_queue_idle_time_nanoseconds_sum` (sum) {#tuist_http_queue_idle_time_nanoseconds_sum-sum}

接続が取得されるのを待機しているアイドル時間。

### `tuist_http_queue_duration_nanoseconds_bucket` (distribution) {#tuist_http_queue_duration_nanoseconds_bucket-distribution}

プールから接続を取得するのにかかる時間。

### `tuist_http_queue_idle_time_nanoseconds_bucket` (distribution) {#tuist_http_queue_idle_time_nanoseconds_bucket-distribution}

接続が取得されるのを待機しているアイドル時間。

### `tuist_http_connection_count` (counter) {#tuist_http_connection_count-counter}

確立された接続の数。

### `tuist_http_connection_duration_nanoseconds_sum` (sum) {#tuist_http_connection_duration_nanoseconds_sum-sum}

ホストに対して接続を確立するのにかかる時間。

### `tuist_http_connection_duration_nanoseconds_bucket` (distribution) {#tuist_http_connection_duration_nanoseconds_bucket-distribution}

ホストに対して接続を確立するのにかかる時間の分布。

### `tuist_http_send_count` (counter) {#tuist_http_send_count-counter}

プールから接続に割り当てられた後に送信されたリクエストの数。

### `tuist_http_send_duration_nanoseconds_sum` (sum) {#tuist_http_send_duration_nanoseconds_sum-sum}

プールから接続に割り当てられた後にリクエストが完了するまでにかかる時間。

### `tuist_http_send_duration_nanoseconds_bucket` (distribution) {#tuist_http_send_duration_nanoseconds_bucket-distribution}

プールから接続に割り当てられた後にリクエストが完了するまでにかかる時間の分布。

### `tuist_http_receive_count` (counter) {#tuist_http_receive_count-counter}

送信されたリクエストに対して受信したレスポンスの数。

### `tuist_http_receive_duration_nanoseconds_sum` (sum) {#tuist_http_receive_duration_nanoseconds_sum-sum}

レスポンスの受信に費やされた時間。

### `tuist_http_receive_duration_nanoseconds_bucket` (distribution) {#tuist_http_receive_duration_nanoseconds_bucket-distribution}

レスポンスの受信に費やされた時間の分布。

### `tuist_http_queue_available_connections` (last_value) {#tuist_http_queue_available_connections-last_value}

キューで利用可能な接続の数。

### `tuist_http_queue_in_use_connections` (last_value) {#tuist_http_queue_in_use_connections-last_value}

使用中のキュー接続の数。
