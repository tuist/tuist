---
{
  "title": "遙測",
  "titleTemplate": ":title | 自行託管 | 伺服器 | 指南 | Tuist",
  "description": "使用 Prometheus 指標、OpenTelemetry 追蹤同日誌轉發嚟監控你嘅 Tuist 伺服器。"
}
---
# 遙測 {#telemetry}

Tuist 提供三種互補嘅可觀測性信號： **指標** (Prometheus)、 **追蹤** (OpenTelemetry) 同 **日誌** (兼容 Loki)。呢三種信號都係可選嘅，而且可以獨立啟用。

## 分散式追蹤 (OpenTelemetry) {#opentelemetry}

Tuist 支援 [OpenTelemetry](https://opentelemetry.io/) 分散式追蹤。啟用後，伺服器會為 HTTP 請求 (Phoenix 同 Bandit)、數據庫查詢 (Ecto)、傳出 HTTP 呼叫 (Finch) 同 Broadway 訊息處理發出追蹤記錄。呢啲追蹤記錄可以幫你了解請求延遲、識別慢查詢，同埋跨服務追蹤請求。

### 設定 {#opentelemetry-configuration}

設定以下環境變數以啟用追蹤匯出：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | OpenTelemetry Collector 嘅 gRPC 端點 (例如 Grafana Alloy、Jaeger 或任何兼容 OTLP 嘅 collector) | 否 | | `http://localhost:4317` |

如果未設定呢個變數，追蹤會被停用，亦唔會增加任何額外開銷。

### 已插樁嘅程式庫 {#opentelemetry-instrumented-libraries}

啟用追蹤後，以下程式庫會自動進行插樁：

- **Bandit** -- HTTP 伺服器連線跨度
- **Phoenix** -- 請求生命週期跨度 (控制器動作、LiveView)
- **Ecto** -- 帶有查詢元數據嘅數據庫查詢跨度
- **Finch** -- 傳出 HTTP 客戶端請求跨度
- **Broadway** -- 訊息處理管道跨度

### Grafana Alloy 設定範例 {#opentelemetry-alloy-example}

如果你使用 [Grafana Alloy](https://grafana.com/docs/alloy/latest/) 作為你嘅 collector，請將其設定為接收 OTLP 追蹤並轉發到你嘅追蹤後端 (例如 Grafana Cloud Tempo)：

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

然後將 `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` 設定為指向 Alloy 實例，例如 `http://alloy:4317`.

## 日誌轉發 (Loki) {#log-forwarding}

Tuist 可以將應用程式日誌轉發至 [Loki](https://grafana.com/oss/loki/)-compatible endpoint。呢個功能可以將日誌同你嘅指標同追蹤數據集中管理，提供完整嘅可觀察性視圖。日誌會透過 Loki HTTP push API (`/loki/api/v1/push`) 推送，並包含 `app` 標籤, `env` 同 `level`.

### 設定 {#log-forwarding-configuration}

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_LOKI_URL` | Loki 兼容 push API endpoint 嘅基礎 URL | 否 | | `http://localhost:3100` |

未設定此變數時，日誌轉發會停用。

### Grafana Alloy 設定範例 {#log-forwarding-alloy-example}

Grafana Alloy 可以使用其 [`loki.source.api`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.api/) component：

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

然後設定 `TUIST_LOKI_URL=http://alloy:3100`.

如果 Loki 實例公開咗 push API，你亦可以直接將 `TUIST_LOKI_URL` 指向該實例。

## Prometheus 指標 {#prometheus-metrics}

你可以使用 [Prometheus](https://prometheus.io/) 同埋例如 [Grafana](https://grafana.com/) 等可視化工具，建立符合你需求嘅自訂儀表板。Prometheus 指標會透過 port 9091 上嘅 `/metrics` endpoint 提供。Prometheus 嘅 [scrape_interval](https://prometheus.io/docs/introduction/first_steps/#configuring-prometheus) 應設定為少於 10_000 秒（我哋建議設定為 30 秒，以平衡可觀察性同指標攝取成本）。

## 真實用戶監控 {#real-user-monitoring}

Tuist 可以使用 [Grafana Faro](https://grafana.com/oss/faro/) Web SDK 報告營銷網站、文件同儀表板嘅瀏覽器效能，該 SDK 已捆綁喺提供嘅 JavaScript 中。佢會捕捉 Core Web Vitals（包括 Largest Contentful Paint）、未捕捉嘅錯誤同頁面瀏覽量，並將佢哋發佈到 [Faro receiver](https://grafana.com/docs/alloy/latest/reference/components/faro/faro.receiver/) 你運行嘅 — 例如 Grafana Alloy 中嘅 `faro.receiver` component，佢會轉發至 Loki 同 Tempo。

### 設定 {#real-user-monitoring-configuration}

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_FARO_COLLECTOR_URL` | 瀏覽器將 Faro payload 發佈到嘅 URL | 否 | | `/-/faro` |

> [!NOTE]
> 真實用戶監控只會在設定 `TUIST_FARO_COLLECTOR_URL` 時啟用。如果冇設定，就唔會收集任何瀏覽器遙測數據，亦唔會載入任何第三方腳本。

使用同源路徑（例如 `/-/faro`）可以避免跨域請求，並保持瀏覽器的內容安全政策不變。請透過你的 ingress 將佢指向你嘅 Faro 接收器。

### 收集嘅內容 {#real-user-monitoring-collected}

- **Web Vitals**: LCP、CLS、INP、FCP 同 TTFB，由瀏覽器自動擷取
- **頁面瀏覽量**: 喺載入同 Phoenix LiveView 導航時記錄
- **視圖**: 每個 payload 都會帶住產生佢嘅部分 — `marketing`, `docs`, `dashboard` 或 `api-docs`
- **錯誤**: 未被捕獲嘅異常同未處理嘅 Promise 拒絕

### 私隱考慮 {#real-user-monitoring-privacy}

- 唔會附加任何用戶身份：payload 唔會包含用戶 ID、電郵或帳戶資料
- 工作階段唔會跨訪問保留，所以唔會將任何資料寫入瀏覽器儲存空間
- 主控台擷取已關閉，所以應用程式日誌輸出永遠唔會從瀏覽器傳送出去

## Elixir 指標 {#elixir-metrics}

預設情況下，我哋會包含 Elixir 運行時、BEAM、Elixir 同埋我哋使用嘅部分庫嘅指標。以下係你可以預期睇到嘅部分指標：

- [應用程式](https://hexdocs.pm/prom_ex/PromEx.Plugins.Application.html)
- [BEAM](https://hexdocs.pm/prom_ex/PromEx.Plugins.Beam.html)
- [Phoenix](https://hexdocs.pm/prom_ex/PromEx.Plugins.Phoenix.html)
- [Phoenix LiveView](https://hexdocs.pm/prom_ex/PromEx.Plugins.PhoenixLiveView.html)
- [Ecto](https://hexdocs.pm/prom_ex/PromEx.Plugins.Ecto.html)
- [Oban](https://hexdocs.pm/prom_ex/PromEx.Plugins.Oban.html)

我哋建議你查閱相關頁面，了解有邊啲指標可用以及如何使用佢哋。

## Runs 指標 {#runs-metrics}

一組同 Tuist Runs 相關嘅指標。

### `tuist_runs_total` (計數器) {#tuist_runs_total-counter}

Tuist Runs 嘅總數。

#### 標籤 {#tuist-runs-total-tags}

| 標籤 | 說明 |
|--- | ---- |
| `name` | 執行咗嘅 `tuist` 指令名稱，例如 `build`, `test` 等 |
| `is_ci` | 布林值，指示執行器係 CI 定係開發者嘅機器 |
| `status` | `success` 時為 `0`, `failure` 時為 `1`. |

### `tuist_runs_duration_milliseconds` (直方圖) {#tuist_runs_duration_milliseconds-histogram}

每次 tuist 執行嘅總耗時，單位為毫秒。

#### 標籤 {#tuist-runs-duration-miliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `name` | 執行咗嘅 `tuist` 指令名稱，例如 `build`, `test` 等 |
| `is_ci` | 布林值，指示執行器係 CI 定係開發者嘅機器 |
| `status` | `success` 時為 `0`, `failure` 時為 `1`. |

## 快取指標 {#cache-metrics}

同 Tuist Cache 相關嘅一組指標

### `tuist_cache_events_total` (counter) {#tuist_cache_events_total-counter}

二進制快取事件嘅總數

#### 標籤 {#tuist-cache-events-total-tags}

| 標籤 | 說明 |
|--- | ---- |
| `event_type` | 可以係 `local_hit`, `remote_hit` 或 `miss`. |

### `tuist_cache_uploads_total` (counter) {#tuist_cache_uploads_total-counter}

上傳至二進制快取嘅次數

### `tuist_cache_uploaded_bytes` (sum) {#tuist_cache_uploaded_bytes-sum}

上傳至二進制快取嘅位元組數

### `tuist_cache_downloads_total` (counter) {#tuist_cache_downloads_total-counter}

二進制快取下載次數

### `tuist_cache_downloaded_bytes` (sum) {#tuist_cache_downloaded_bytes-sum}

從二進制快取下載嘅位元組數

---

## Previews 指標 {#previews-metrics}

同 Previews 功能相關嘅一組指標

### `tuist_previews_uploads_total` (sum) {#tuist_previews_uploads_total-counter}

上傳嘅 Previews 總數

### `tuist_previews_downloads_total` (sum) {#tuist_previews_downloads_total-counter}

下載嘅 Previews 總數

---

## 儲存指標 {#storage-metrics}

同遠端儲存（例如 s3）中產物儲存相關嘅一組指標

> [!TIP]
> 呢啲指標有助於了解儲存操作嘅效能並識別潛在嘅瓶頸


### `tuist_storage_get_object_size_size_bytes` (histogram) {#tuist_storage_get_object_size_size_bytes-histogram}

從遠端儲存提取嘅物件大小（以位元組計）

#### 標籤 {#tuist-storage-get-object-size-size-bytes-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |


### `tuist_storage_get_object_size_duration_miliseconds` (histogram) {#tuist_storage_get_object_size_duration_miliseconds-histogram}

從遠端儲存空間獲取物件大小所需嘅時間（以毫秒為單位）。

#### 標籤 {#tuist-storage-get-object-size-duration-miliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |


### `tuist_storage_get_object_size_count` (counter) {#tuist_storage_get_object_size_count-counter}

從遠端儲存空間獲取物件大小嘅次數。

#### 標籤 {#tuist-storage-get-object-size-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |

### `tuist_storage_delete_all_objects_duration_milliseconds` (histogram) {#tuist_storage_delete_all_objects_duration_milliseconds-histogram}

從遠端儲存空間刪除所有物件所需嘅時間（以毫秒為單位）。

#### 標籤 {#tuist-storage-delete-all-objects-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `project_slug` | 正在刪除物件嘅專案 slug。 |


### `tuist_storage_delete_all_objects_count` (counter) {#tuist_storage_delete_all_objects_count-counter}

從遠端儲存空間刪除所有專案物件嘅次數。

#### 標籤 {#tuist-storage-delete-all-objects-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `project_slug` | 正在刪除物件嘅專案 slug。 |


### `tuist_storage_multipart_start_upload_duration_milliseconds` (histogram) {#tuist_storage_multipart_start_upload_duration_milliseconds-histogram}

開始上傳到遠端儲存空間所需嘅時間（以毫秒為單位）。

#### 標籤 {#tuist-storage-multipart-start-upload-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |

### `tuist_storage_multipart_start_upload_duration_count` (counter) {#tuist_storage_multipart_start_upload_duration_count-counter}

開始上傳到遠端儲存空間嘅次數。

#### 標籤 {#tuist-storage-multipart-start-upload-duration-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |


### `tuist_storage_get_object_as_string_duration_milliseconds` (histogram) {#tuist_storage_get_object_as_string_duration_milliseconds-histogram}

從遠端儲存空間將物件作為字串獲取所需嘅時間（以毫秒為單位）。

#### 標籤 {#tuist-storage-get-object-as-string-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |

### `tuist_storage_get_object_as_string_count` (計數) {#tuist_storage_get_object_as_string_count-count}

從遠端儲存體以字串形式提取物件的次數。

#### 標籤 {#tuist-storage-get-object-as-string-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |


### `tuist_storage_check_object_existence_duration_milliseconds` (直方圖) {#tuist_storage_check_object_existence_duration_milliseconds-histogram}

檢查遠端儲存體中物件是否存在的耗時（以毫秒為單位）。

#### 標籤 {#tuist-storage-check-object-existence-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |

### `tuist_storage_check_object_existence_count` (計數) {#tuist_storage_check_object_existence_count-count}

檢查遠端儲存體中物件是否存在的次數。

#### 標籤 {#tuist-storage-check-object-existence-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |

### `tuist_storage_generate_download_presigned_url_duration_milliseconds` (直方圖) {#tuist_storage_generate_download_presigned_url_duration_milliseconds-histogram}

為遠端儲存體中的物件產生下載預簽名 URL 的耗時（以毫秒為單位）。

#### 標籤 {#tuist-storage-generate-download-presigned-url-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |


### `tuist_storage_generate_download_presigned_url_count` (計數) {#tuist_storage_generate_download_presigned_url_count-count}

為遠端儲存體中的物件產生下載預簽名 URL 的次數。

#### 標籤 {#tuist-storage-generate-download-presigned-url-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |

### `tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds` (直方圖) {#tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds-histogram}

為遠端儲存體中的物件產生分片上傳預簽名 URL 的耗時（以毫秒為單位）。

#### 標籤 {#tuist-storage-multipart-generate-upload-part-presigned-url-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |
| `part_number` | 正在上傳物件嘅分片編號。 |
| `upload_id` | 分片上傳嘅上傳 ID。 |

### `tuist_storage_multipart_generate_upload_part_presigned_url_count` (計數) {#tuist_storage_multipart_generate_upload_part_presigned_url_count-count}

為遠端儲存空間中嘅物件生成分片上傳預簽名 URL 嘅次數。

#### 標籤 {#tuist-storage-multipart-generate-upload-part-presigned-url-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |
| `part_number` | 正在上傳物件嘅分片編號。 |
| `upload_id` | 分片上傳嘅上傳 ID。 |

### `tuist_storage_multipart_complete_upload_duration_milliseconds` (直方圖) {#tuist_storage_multipart_complete_upload_duration_milliseconds-histogram}

完成上傳到遠端儲存空間所需嘅時間（以毫秒為單位）。

#### 標籤 {#tuist-storage-multipart-complete-upload-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |
| `upload_id` | 分片上傳嘅上傳 ID。 |


### `tuist_storage_multipart_complete_upload_count` (計數) {#tuist_storage_multipart_complete_upload_count-count}

完成上傳到遠端儲存空間嘅總次數。

#### 標籤 {#tuist-storage-multipart-complete-upload-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件嘅查找鍵。 |
| `upload_id` | 分片上傳嘅上傳 ID。 |

---

## 驗證指標 {#authentication-metrics}

同驗證相關嘅一組指標。

### `tuist_authentication_token_refresh_error_total` (計數器) {#tuist_authentication_token_refresh_error_total-counter}

權杖刷新錯誤嘅總數。

#### 標籤 {#tuist-authentication-token-refresh-error-total-tags}

| 標籤 | 說明 |
|--- | ---- |
| `cli_version` | 遇到錯誤嘅 Tuist CLI 版本。 |
| `reason` | 權杖刷新錯誤嘅原因，例如 `invalid_token_type` 或 `invalid_token`. |

---

## 專案指標 {#projects-metrics}

同專案相關嘅一組指標。

### `tuist_projects_total` (最後值) {#tuist_projects_total-last_value}

專案嘅總數。

---

## 帳戶指標 {#accounts-metrics}

同帳戶（用戶同組織）相關嘅一組指標。

### `tuist_accounts_organizations_total` (最後值) {#tuist_accounts_organizations_total-last_value}

組織總數

### `tuist_accounts_users_total` (last_value) {#tuist_accounts_users_total-last_value}

用戶總數


## 數據庫指標 {#database-metrics}

同數據庫連接相關嘅一組指標

Repo pool 指標每 100ms 喺內部取樣一次，然後透過 `/metrics` 暴露畀 Prometheus。下方嘅 `last_value` 指標顯示抓取時最新嘅 pool 狀態。再下方嘅壓力指標係由嗰啲 100ms 取樣計算出嚟嘅總和，即使喺下次抓取前已經恢復，都可以更容易察覺短暫嘅飽和情況。

### `tuist_repo_pool_checkout_queue_length` (last_value) {#tuist_repo_pool_checkout_queue_length-last_value}

佇列中等待分配畀數據庫連接嘅數據庫查詢數量

#### 標籤 {#tuist_repo_pool_checkout_queue_length-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出指標嘅 repository，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_ready_conn_count` (last_value) {#tuist_repo_pool_ready_conn_count-last_value}

準備好分配畀數據庫查詢嘅數據庫連接數量

#### 標籤 {#tuist_repo_pool_ready_conn_count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出指標嘅 repository，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_size` (last_value) {#tuist_repo_pool_size-last_value}

pool 中設定嘅連接數量

#### 標籤 {#tuist_repo_pool_size-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出指標嘅 repository，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_total_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_total_samples_sum-sum}

repo pool 輪詢嘅總次數（每次輪詢增加 1）。計算繁忙或饑餓百分比時，請用呢個數做分母：`rate(busy_samples) / rate(total_samples)` 或 `rate(starved_samples) / rate(total_samples)`.

#### 標籤 {#tuist_repo_pool_checkout_queue_total_samples_sum-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出指標嘅 repository，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_observed_sum` (sum) {#tuist_repo_pool_checkout_queue_observed_sum-sum}

跨 repo pool 輪詢觀察到嘅排隊 checkout 請求總和。呢個指標有助於偵測 pool 競爭嘅短暫爆發，呢啲情況可能單靠最新嘅佇列長度取樣睇唔到。

#### 標籤 {#tuist_repo_pool_checkout_queue_observed_sum-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出指標嘅 repository，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_busy_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_busy_samples_sum-sum}

repo pool 輪詢期間，至少有一個資料庫 checkout 請求喺隊列中等待嘅次數。

#### 標籤 {#tuist_repo_pool_checkout_queue_busy_samples_total-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出指標嘅 repository，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_starved_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_starved_samples_sum-sum}

repo pool 輪詢期間，checkout 請求被排入隊列且冇可用就緒連接嘅次數。如果呢度持續增加，通常代表 pool 已經飽和。

#### 標籤 {#tuist_repo_pool_checkout_queue_starved_samples_total-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出指標嘅 repository，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_db_connection_connected` (counter) {#tuist_repo_pool_db_connection_connected-counter}

已經同資料庫建立嘅連接數量。

### `tuist_repo_pool_db_connection_disconnected` (counter) {#tuist_repo_pool_db_connection_disconnected-counter}

已經同資料庫中斷嘅連接數量。

#### 標籤 {#tuist_repo_pool_db_connection_connected_and_disconnected-tags}

| 標籤 | 說明 |
|--- | ---- |
| `tag` | 識別發出指標嘅 repository 嘅 DBConnection listener 標籤。 |

## HTTP 指標 {#http-metrics}

一組同 Tuist 透過 HTTP 與其他服務互動相關嘅指標。

### `tuist_http_request_count` (counter) {#tuist_http_request_count-last_value}

傳出 HTTP 請求嘅數量。

### `tuist_http_request_duration_nanoseconds_sum` (sum) {#tuist_http_request_duration_nanoseconds_sum-last_value}

傳出請求持續時間嘅總和（包括佢哋等待分配給連接嘅時間）。

### `tuist_http_request_duration_nanoseconds_bucket` (distribution) {#tuist_http_request_duration_nanoseconds_bucket-distribution}
傳出請求持續時間嘅分佈（包括佢哋等待分配給連接嘅時間）。

### `tuist_http_queue_count` (counter) {#tuist_http_queue_count-counter}

已經從 pool 中檢索嘅請求數量。

### `tuist_http_queue_duration_nanoseconds_sum` (sum) {#tuist_http_queue_duration_nanoseconds_sum-sum}

從連線池取得連線所需嘅時間。

### `tuist_http_queue_idle_time_nanoseconds_sum` (sum) {#tuist_http_queue_idle_time_nanoseconds_sum-sum}

連線閒置等待被取得嘅時間。

### `tuist_http_queue_duration_nanoseconds_bucket` (distribution) {#tuist_http_queue_duration_nanoseconds_bucket-distribution}

從連線池取得連線所需嘅時間。

### `tuist_http_queue_idle_time_nanoseconds_bucket` (distribution) {#tuist_http_queue_idle_time_nanoseconds_bucket-distribution}

連線閒置等待被取得嘅時間。

### `tuist_http_connection_count` (counter) {#tuist_http_connection_count-counter}

已建立嘅連線數量。

### `tuist_http_connection_duration_nanoseconds_sum` (sum) {#tuist_http_connection_duration_nanoseconds_sum-sum}

向主機建立連線所需嘅時間。

### `tuist_http_connection_duration_nanoseconds_bucket` (distribution) {#tuist_http_connection_duration_nanoseconds_bucket-distribution}

向主機建立連線所需時間嘅分佈。

### `tuist_http_send_count` (counter) {#tuist_http_send_count-counter}

獲分配連線池連線後已發送嘅請求數量。

### `tuist_http_send_duration_nanoseconds_sum` (sum) {#tuist_http_send_duration_nanoseconds_sum-sum}

獲分配連線池連線後請求完成所需嘅時間。

### `tuist_http_send_duration_nanoseconds_bucket` (distribution) {#tuist_http_send_duration_nanoseconds_bucket-distribution}

獲分配連線池連線後請求完成所需時間嘅分佈。

### `tuist_http_receive_count` (counter) {#tuist_http_receive_count-counter}

已發送請求所接收到嘅回應數量。

### `tuist_http_receive_duration_nanoseconds_sum` (sum) {#tuist_http_receive_duration_nanoseconds_sum-sum}

接收回應所花費嘅時間。

### `tuist_http_receive_duration_nanoseconds_bucket` (distribution) {#tuist_http_receive_duration_nanoseconds_bucket-distribution}

接收回應所花費時間嘅分佈。

### `tuist_http_queue_available_connections` (last_value) {#tuist_http_queue_available_connections-last_value}

佇列中可用嘅連線數量。

### `tuist_http_queue_in_use_connections` (last_value) {#tuist_http_queue_in_use_connections-last_value}

佇列中正在使用嘅連線數量。
